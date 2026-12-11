#!/usr/bin/env python
"""
Architecture sweep for the spiking CNN: train candidate networks and score them
in float and in the hardware's fixed-point arithmetic.

An architecture is a string of layers separated by '-':
    c<N>     Conv2d(<in>, N, 5) + Leaky        (5x5, stride 1, no padding)
    c<N>k<K> same with a KxK kernel
    p        2x2 max pool of the spikes (an OR of 4 spikes in hardware)
    h<N>     Linear(<in>, N) + Leaky           (hidden fully connected layer)
The output layer Linear(<in>, 10) + Leaky is always added.
    "c3"            the current design
    "c8-p"          8 filters, pooled, then the output layer
    "c8-h64"        8 filters, a 64-neuron hidden layer, then the output layer

Every network is trained the same way (rate-coded input, Adam, ce_rate_loss,
beta 0.5) so the architectures can be compared. Each is then scored on the full
10,000-image MNIST test set:
    float     the snnTorch model, rate-coded input
    fixed     the same arithmetic as the RTL: weights rounded to FRAC fractional
              bits and saturated to WWIDTH bits, sums and voltages wrapped at
              DWIDTH bits, lky_neuron's v' = (v >>> 1) + I - reset * 2^FRAC

    python model/arch_sweep.py --archs c3 c8 c8-p --epochs 3
    python model/arch_sweep.py --archs c8-p --steps-eval 10 25 50
"""

import argparse
import json
import time
from pathlib import Path

import numpy as np
import torch
import torch.nn as nn
import torch.nn.functional as F
import snntorch as snn
from snntorch import spikegen, surrogate, utils
from snntorch import functional as SF
from torch.utils.data import DataLoader
from torchvision import datasets, transforms

ROOT = Path(__file__).resolve().parent.parent
DATA_PATH = "/tmp/data/mnist"
OUT_DIR = ROOT / "model" / "arch_sweep"
BETA = 0.5


def device():
    if torch.cuda.is_available():
        return torch.device("cuda")
    if torch.backends.mps.is_available():
        return torch.device("mps")
    return torch.device("cpu")


def parse(arch):
    """arch string -> list of (kind, arg) layers."""
    layers = []
    for tok in arch.split("-"):
        if tok == "p":
            layers.append(("p", 2))
        elif tok[0] == "c":
            n, _, k = tok[1:].partition("k")
            layers.append(("c", (int(n), int(k) if k else 5)))
        elif tok[0] == "h":
            layers.append(("h", int(tok[1:])))
        else:
            raise ValueError(tok)
    return layers


def build(arch):
    grad = surrogate.fast_sigmoid(slope=25)
    mods, ch, dim, flat = [], 1, 28, None
    for kind, a in parse(arch):
        if kind == "c":
            n, k = a
            mods += [nn.Conv2d(ch, n, k), snn.Leaky(beta=BETA, spike_grad=grad, init_hidden=True)]
            ch, dim = n, dim - k + 1
        elif kind == "p":
            mods.append(nn.MaxPool2d(2))
            dim //= 2
        elif kind == "h":
            if flat is None:
                mods.append(nn.Flatten())
                flat = ch * dim * dim
            mods += [nn.Linear(flat, a), snn.Leaky(beta=BETA, spike_grad=grad, init_hidden=True)]
            flat = a
    if flat is None:
        mods.append(nn.Flatten())
        flat = ch * dim * dim
    mods += [nn.Linear(flat, 10), snn.Leaky(beta=BETA, spike_grad=grad, init_hidden=True, output=True)]
    return nn.Sequential(*mods)


def run(net, spikes):
    utils.reset(net)
    out = []
    for t in range(spikes.shape[0]):
        s, _ = net(spikes[t])
        out.append(s)
    return torch.stack(out)


def loaders():
    tf = transforms.Compose([transforms.ToTensor()])
    tr = datasets.MNIST(DATA_PATH, train=True, download=True, transform=tf)
    te = datasets.MNIST(DATA_PATH, train=False, download=True, transform=tf)
    return (DataLoader(tr, batch_size=128, shuffle=True, drop_last=True),
            DataLoader(te, batch_size=500, shuffle=False))


def train(arch, epochs, steps, lr, seed):
    torch.manual_seed(seed)
    dev = device()
    net = build(arch).to(dev)
    train_loader, _ = loaders()
    opt = torch.optim.Adam(net.parameters(), lr=lr)
    sched = torch.optim.lr_scheduler.CosineAnnealingLR(opt, epochs * len(train_loader))
    loss_fn = SF.ce_rate_loss()
    for ep in range(epochs):
        net.train()
        for data, tgt in train_loader:
            data, tgt = data.to(dev), tgt.to(dev)
            loss = loss_fn(run(net, spikegen.rate(data, num_steps=steps)), tgt)
            opt.zero_grad()
            loss.backward()
            opt.step()
            sched.step()
    return net.cpu().eval()


def test_spikes(steps, seed=1):
    """Rate-coded test set, the same spikes for every network: [T, 10000, 1, 28, 28] uint8."""
    _, test_loader = loaders()
    g = torch.Generator().manual_seed(seed)
    xs, ys = [], []
    for data, tgt in test_loader:
        xs.append((torch.rand((steps,) + data.shape, generator=g) < data).to(torch.uint8))
        ys.append(tgt)
    return torch.cat(xs, 1), torch.cat(ys)


@torch.no_grad()
def float_acc(net, spikes, labels):
    ok = 0
    for i in range(0, labels.numel(), 500):
        out = run(net, spikes[:, i:i + 500].float())
        ok += (out.sum(0).argmax(1) == labels[i:i + 500]).sum().item()
    return 100 * ok / labels.numel()


@torch.no_grad()
def fixed_acc(net, spikes, labels, dwidth, frac, wwidth):
    """Hardware arithmetic. Integers held in float64 (exact well past 2^40)."""
    thr = float(1 << frac)
    lo, hi = -(1 << (wwidth - 1)), (1 << (wwidth - 1)) - 1
    m = float(1 << dwidth)

    def q(t):
        return torch.clamp(torch.floor(t.double() * thr + 0.5), lo, hi)

    def wrap(a):
        return torch.remainder(a + m / 2, m) - m / 2

    layers, sat, total = [], 0, 0
    for mod in net:
        if isinstance(mod, (nn.Conv2d, nn.Linear)):
            raw = torch.floor(mod.weight.double() * thr + 0.5)
            sat += int(((raw < lo) | (raw > hi)).sum()) + int(((torch.floor(mod.bias.double() * thr + 0.5) < lo) |
                                                               (torch.floor(mod.bias.double() * thr + 0.5) > hi)).sum())
            total += mod.weight.numel() + mod.bias.numel()
            layers.append((type(mod).__name__, q(mod.weight), q(mod.bias)))
        elif isinstance(mod, nn.MaxPool2d):
            layers.append(("pool", None, None))
        elif isinstance(mod, nn.Flatten):
            layers.append(("flat", None, None))

    ok = ovf = 0
    for i in range(0, labels.numel(), 500):
        x_all = spikes[:, i:i + 500].double()
        v = [None] * len(layers)
        cnt = 0
        for t in range(x_all.shape[0]):
            x = x_all[t]
            for j, (kind, w, b) in enumerate(layers):
                if kind == "pool":
                    x = F.max_pool2d(x, 2)
                    continue
                if kind == "flat":
                    x = x.flatten(1)
                    continue
                cur = F.conv2d(x, w, b) if kind == "Conv2d" else F.linear(x, w, b)
                cw = wrap(cur)
                ovf += int((cw != cur).sum())
                vj = torch.zeros_like(cw) if v[j] is None else v[j]
                reset = (vj > thr).double()
                vn = torch.floor(vj / 2) + cw - reset * thr
                vw = wrap(vn)
                ovf += int((vw != vn).sum())
                v[j] = vw
                x = (vw > thr).double()
            cnt = cnt + x
        ok += (cnt.argmax(1) == labels[i:i + 500]).sum().item()   # ties -> lowest index, like the RTL
    return 100 * ok / labels.numel(), ovf, sat, total


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--archs", nargs="+", required=True)
    ap.add_argument("--epochs", type=int, default=3)
    ap.add_argument("--steps", type=int, default=25, help="time steps for training (default 25)")
    ap.add_argument("--steps-eval", type=int, nargs="+", default=[50], help="time steps to test with")
    ap.add_argument("--lr", type=float, default=5e-3)
    ap.add_argument("--seed", type=int, default=0)
    ap.add_argument("--fixed", nargs="*", default=["12:4:4", "12:4:6"],
                    help="DWIDTH:FRAC:WWIDTH formats to score (default 12:4:4 12:4:6)")
    ap.add_argument("--tag", default="", help="suffix for saved weights/results")
    args = ap.parse_args()

    OUT_DIR.mkdir(exist_ok=True)
    tests = {s: test_spikes(s) for s in args.steps_eval}
    fmts = [tuple(int(x) for x in f.split(":")) for f in args.fixed]

    for arch in args.archs:
        t0 = time.time()
        net = train(arch, args.epochs, args.steps, args.lr, args.seed)
        name = f"{arch}_e{args.epochs}_s{args.steps}{args.tag}"
        torch.save(net.state_dict(), OUT_DIR / f"{name}.pt")
        nparams = sum(p.numel() for p in net.parameters())
        res = {"arch": arch, "epochs": args.epochs, "train_steps": args.steps, "params": nparams,
               "train_s": round(time.time() - t0)}
        for s, (sp, lab) in tests.items():
            res[f"float@{s}"] = float_acc(net, sp, lab)
            for d, f, w in fmts:
                acc, ovf, sat, tot = fixed_acc(net, sp, lab, d, f, w)
                res[f"Q{d - f}.{f}w{w}@{s}"] = acc
                res[f"Q{d - f}.{f}w{w}@{s}_ovf"] = ovf
                res[f"Q{d - f}.{f}w{w}_sat"] = sat
        print(json.dumps(res), flush=True)
        with open(OUT_DIR / "results.jsonl", "a") as fh:
            fh.write(json.dumps(res) + "\n")


if __name__ == "__main__":
    main()
