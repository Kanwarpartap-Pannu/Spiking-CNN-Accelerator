#!/usr/bin/env python
"""Link the snnTorch model to the RTL.

Network ("c16-p", chosen with model/arch_sweep.py):
    Conv2d(1, 16, 5) -> Leaky -> 2x2 max pool of the spikes -> Linear(16*12*12, 10) -> Leaky
trained at 25 time steps, run in hardware for NUM_STEPS = 2.

Trains (or loads) the network, then writes everything the RTL needs into
rtl/utils/export/:

    image.txt            one MNIST test image, 784 pixels, row-major, 8-bit hex
    conv_w00..15.txt     conv filter per channel: 25 weights (kh*5+kw) then the bias
    lin_w0..9.txt        Linear weights per output neuron: 144 lines (one per pooled
                         position p = row*12 + col), each line one 16*WWIDTH-bit word
                         {channel 15, ..., channel 1, channel 0}
    lin_b.txt            Linear bias per output neuron
    expected_spikes.txt  output spikes per time step from the bit-exact golden model
    expected_counts.txt  spike count per output neuron from the golden model
    expected_label.txt   true label, golden prediction, float-model prediction

  and a batch of images for the UART test (fpga_top_tb), sent one after another:

    mnist_count.txt      number of images in the batch
    mnist_images.txt     the images back to back, 784 lines each
    mnist_expected.txt   14 lines per image: test-set index, label, golden prediction,
                         float prediction, then the 10 golden spike counts

Number format: signed fixed point with FRAC fractional bits (value * 2^FRAC,
rounded), two's complement, threshold 1.0 = 2^FRAC.
  WIDTH   bits of the datapath: conv sums, accumulator sums, membrane voltages.
          Arithmetic wraps at WIDTH bits like the hardware; the golden model
          counts any wrap as an overflow. Default 12 (Q8.4: 8 integer bits keep
          the output voltages from overflowing).
  WWIDTH  bits of each stored weight and bias, same FRAC. The hardware
          sign-extends them to WIDTH, so the arithmetic is unchanged; values that
          don't fit are saturated at export (and counted). Default 4.
The format, the channel count and the number of time steps are also written to
rtl/utils/export/fixed_point.svh, which the RTL includes, so it always matches
the exported files.

The golden model copies the hardware exactly: the same LFSR spike encoder, integer
conv / Linear sums, the OR pooling, and the leaky neuron with beta = 0.5 as an arithmetic shift,
threshold 2^FRAC and reset by subtraction. sys_top_tb compares the RTL against it
spike for spike.

Training uses rate-coded input spikes (spike = random < pixel), the same encoding
the hardware's spike encoder uses, so the trained weights suit the hardware.

    python model/export_rtl.py               # train once (4 epochs), then export test image 0
    python model/export_rtl.py --index 7     # export a different test image
    python model/export_rtl.py --retrain     # train again even if weights exist
    python model/export_rtl.py --batch 20    # UART batch: test images 0..19 (default 10)
    python model/export_rtl.py --width 16 --frac 8   # another datapath format (Q8.8)
    python model/export_rtl.py --wwidth 5            # 5-bit weights (largest ones saturate)
"""

import argparse
from pathlib import Path

import numpy as np
import torch
import torch.nn as nn
import snntorch as snn
from snntorch import spikegen, surrogate, utils
from snntorch import functional as SF
from torch.utils.data import DataLoader
from torchvision import datasets, transforms

ROOT = Path(__file__).resolve().parent.parent
EXPORT_DIR = ROOT / "rtl" / "utils" / "export"
WEIGHTS_PT = ROOT / "model" / "snn_weights.pt"
DATA_PATH = "/tmp/data/mnist"

# ---- must match the RTL ---------------------------------------------------------
DIM = 28                 # image size (snn_top DIMENSIONS)
K = 5                    # conv kernel
OUT = DIM - K + 1        # 24: conv output size
NUM_WIN = OUT * OUT      # 576 windows per time step
CH = 16                  # conv channels
POOL = 2                 # 2x2 max pool of the conv spikes (OR)
PO = OUT // POOL         # 12: pooled size
NPOS = PO * PO           # 144 pooled positions = Linear layer addresses
NOUT = 10                # output neurons
# number format (set by --width / --frac through set_format)
WIDTH = 12               # datapath bits: sums and voltages
FRAC = 4                 # fractional bits: Q(WIDTH-FRAC).FRAC
WWIDTH = 4               # stored weight / bias bits (same FRAC)
SCALE = 1 << FRAC        # 1.0
THRESH = 1 << FRAC       # lky_neuron THRESH = 1.0
BETA_SHIFT = 1           # beta = 0.5 (lky_neuron BETA_SHIFT)
LFSR_SEED = 0xACE1       # spike_encoder seed
NUM_STEPS = 2            # time steps per image in hardware
TRAIN_STEPS = 25         # time steps used for training (more steps train better)

# ---- float model (same as spiking_net.py) -----------------------------------------
BETA = 0.5


def build_net():
    spike_grad = surrogate.fast_sigmoid(slope=25)
    return nn.Sequential(
        nn.Conv2d(1, CH, K),
        snn.Leaky(beta=BETA, spike_grad=spike_grad, init_hidden=True),
        nn.MaxPool2d(POOL),
        nn.Flatten(),
        nn.Linear(CH * PO * PO, NOUT),
        snn.Leaky(beta=BETA, spike_grad=spike_grad, init_hidden=True, output=True),
    )


def forward_pass(net, spikes_in):
    """spikes_in: [T, B, 1, 28, 28] -> output spikes [T, B, 10]."""
    utils.reset(net)
    spk_rec = []
    for t in range(spikes_in.shape[0]):
        spk_out, _ = net(spikes_in[t])
        spk_rec.append(spk_out)
    return torch.stack(spk_rec)


def get_device():
    if torch.cuda.is_available():
        return torch.device("cuda")
    if torch.backends.mps.is_available():
        return torch.device("mps")
    return torch.device("cpu")


def mnist(train):
    transform = transforms.Compose([transforms.ToTensor()])
    return datasets.MNIST(DATA_PATH, train=train, download=True, transform=transform)


def train(epochs):
    device = get_device()
    print(f"training on {device} for {epochs} epoch(s), {TRAIN_STEPS} time steps, rate-coded input")
    train_loader = DataLoader(mnist(True), batch_size=128, shuffle=True, drop_last=True)
    test_loader = DataLoader(mnist(False), batch_size=128, shuffle=False)

    net = build_net().to(device)
    torch.manual_seed(0)
    optimizer = torch.optim.Adam(net.parameters(), lr=5e-3, betas=(0.9, 0.999))
    sched = torch.optim.lr_scheduler.CosineAnnealingLR(optimizer, epochs * len(train_loader))
    loss_fn = SF.ce_rate_loss()

    for epoch in range(epochs):
        net.train()
        for it, (data, targets) in enumerate(train_loader):
            data, targets = data.to(device), targets.to(device)
            spk_rec = forward_pass(net, spikegen.rate(data, num_steps=TRAIN_STEPS))
            loss = loss_fn(spk_rec, targets)
            optimizer.zero_grad()
            loss.backward()
            optimizer.step()
            sched.step()
            if it % 50 == 0:
                print(f"  epoch {epoch} iter {it:3d}  loss {loss.item():.3f}")

    net.eval()
    correct = total = 0
    with torch.no_grad():
        for data, targets in test_loader:
            data, targets = data.to(device), targets.to(device)
            spk_rec = forward_pass(net, spikegen.rate(data, num_steps=NUM_STEPS))
            correct += (spk_rec.sum(0).argmax(1) == targets).sum().item()
            total += targets.numel()
    print(f"float model test accuracy at {NUM_STEPS} time steps: {100 * correct / total:.2f}%")

    net = net.cpu()
    torch.save(net.state_dict(), WEIGHTS_PT)
    print(f"saved weights to {WEIGHTS_PT.relative_to(ROOT)}")
    return net


# ---- number format --------------------------------------------------------------------
def set_format(width, frac, wwidth=None):
    """Select the fixed-point format used by quantize / wrap / golden / export.
    wwidth: stored weight bits (default = width)."""
    global WIDTH, FRAC, WWIDTH, SCALE, THRESH
    wwidth = width if wwidth is None else wwidth
    assert 2 <= width <= 32 and 0 <= frac < width and 2 <= wwidth <= width, (width, frac, wwidth)
    WIDTH, FRAC, WWIDTH = width, frac, wwidth
    SCALE = THRESH = 1 << frac


def fmt_name():
    return f"Q{WIDTH - FRAC}.{FRAC} ({WIDTH}-bit datapath, {WWIDTH}-bit weights)"


def min_wwidth(net):
    """Narrowest weight width that holds every quantized weight and bias exactly."""
    q = quantize_net(net, width=WIDTH)
    lo = min(int(v.min()) for v in q.values())
    hi = max(int(v.max()) for v in q.values())
    return max((-lo - 1).bit_length(), hi.bit_length()) + 1


def wrap(a):
    """Two's complement wrap to WIDTH bits, what the hardware adders do on overflow."""
    m = 1 << WIDTH
    return ((np.asarray(a, dtype=np.int64) + (m >> 1)) % m) - (m >> 1)


# ---- quantization -------------------------------------------------------------------
def quantize(t, stats=None, width=None):
    """float tensor -> fixed-point int64 array: round(value * 2^FRAC), saturated to
    width bits (default WWIDTH). stats (dict) counts saturated values under 'saturated'."""
    width = WWIDTH if width is None else width
    q = np.floor(t.detach().cpu().numpy().astype(np.float64) * SCALE + 0.5).astype(np.int64)
    lo, hi = -(1 << (width - 1)), (1 << (width - 1)) - 1
    if stats is not None:
        stats["saturated"] = stats.get("saturated", 0) + int(((q < lo) | (q > hi)).sum())
    return np.clip(q, lo, hi)


def quantize_net(net, stats=None, width=None):
    """All weights and biases, WWIDTH bits each (or width)."""
    sd = net.state_dict()
    return {
        "conv_w": quantize(sd["0.weight"], stats, width)[:, 0],    # [16, 5, 5]
        "conv_b": quantize(sd["0.bias"], stats, width),            # [16]
        "lin_w": quantize(sd["4.weight"], stats, width),           # [10, 2304], index c*144 + p
        "lin_b": quantize(sd["4.bias"], stats, width),             # [10]
    }


def hexw(v, n=1):
    """n weights packed into one hex word, WWIDTH bits each, first value in the low bits."""
    word = 0
    for k, x in enumerate(v if n > 1 else [v]):
        x = int(x)
        assert -(1 << (WWIDTH - 1)) <= x < (1 << (WWIDTH - 1)), x
        word |= (x & ((1 << WWIDTH) - 1)) << (k * WWIDTH)
    return f"{word:0{(n * WWIDTH + 3) // 4}x}"


# ---- bit-exact model of the hardware --------------------------------------------------
def lfsr_spikes(image_u8, num_steps, seed=LFSR_SEED):
    """Input spikes exactly as spike_encoder makes them: the LFSR steps once per pixel
    sent (raster order, one pass per time step), spike = lfsr[15:8] < pixel.
    Returns (spikes [T, 28, 28], LFSR state afterwards). The hardware LFSR is never
    reset, so the next image starts from that state."""
    pix = image_u8.reshape(-1).astype(np.int64)
    out = np.zeros((num_steps, pix.size), dtype=np.int64)
    s = seed
    for t in range(num_steps):
        for k in range(pix.size):
            out[t, k] = 1 if (s >> 8) < pix[k] else 0
            fb = ((s >> 15) ^ (s >> 13) ^ (s >> 12) ^ (s >> 10)) & 1
            s = ((s << 1) & 0xFFFF) | fb
    return out.reshape(num_steps, DIM, DIM), s


def lif(v, current, stats=None):
    """lky_neuron: reset = v > THRESH; v' = (v >>> 1) + I - reset*THRESH; spk = v' > THRESH.
    WIDTH-bit wrap like the hardware."""
    reset = (v > THRESH).astype(np.int64)
    v_new = checked_wrap((v >> BETA_SHIFT) + current - reset * THRESH, stats)
    return v_new, (v_new > THRESH).astype(np.int64)


def checked_wrap(a, stats=None):
    """wrap() and count the values that did not fit (stats['overflow'])."""
    w = wrap(a)
    if stats is not None:
        stats["overflow"] = stats.get("overflow", 0) + int((w != a).sum())
    return w


def golden(spikes_in, q, stats=None):
    """Integer forward pass, the same arithmetic as the RTL (WIDTH-bit wrap).
    Returns output spikes [T, 10]. stats (dict) counts wrapped values under 'overflow'.

    Wrapping only the end result of each sum is exact: two's complement addition
    modulo 2^WIDTH gives the same bits whatever order the hardware adds in."""
    cw, cb, lw, lb = q["conv_w"], q["conv_b"], q["lin_w"], q["lin_b"]
    v1 = np.zeros((CH, OUT, OUT), dtype=np.int64)
    v2 = np.zeros(NOUT, dtype=np.int64)
    out = np.zeros((spikes_in.shape[0], NOUT), dtype=np.int64)
    for t, s in enumerate(spikes_in):
        cur1 = np.broadcast_to(cb[:, None, None], (CH, OUT, OUT)).copy()
        for kh in range(K):
            for kw in range(K):
                cur1 += cw[:, kh, kw, None, None] * s[None, kh:kh + OUT, kw:kw + OUT]
        cur1 = checked_wrap(cur1, stats)
        v1, spk1 = lif(v1, cur1, stats)
        pooled = spk1.reshape(CH, PO, POOL, PO, POOL).max(axis=(2, 4))   # OR of each 2x2 block
        cur2 = checked_wrap(lb + lw @ pooled.reshape(-1), stats)  # flatten order: channel, row, col
        v2, spk2 = lif(v2, cur2, stats)
        out[t] = spk2
    return out


def float_model_spikes(net, spikes_in):
    """The float snnTorch model on the very same input spikes."""
    x = torch.tensor(spikes_in, dtype=torch.float32)[:, None, None, :, :]
    with torch.no_grad():
        return forward_pass(net, x)[:, 0, :].numpy().astype(np.int64)


# ---- export ----------------------------------------------------------------------------
def write(name, header, lines):
    path = EXPORT_DIR / name
    path.write_text("".join(f"// {h}\n" for h in header) + "\n".join(lines) + "\n")
    return path


def export(net, index, golden_eval, batch, batch_start):
    EXPORT_DIR.mkdir(parents=True, exist_ok=True)
    qstats = {}
    q = quantize_net(net, qstats)
    write("fixed_point.svh",
          [f"number format, channels and time steps written by model/export_rtl.py: {fmt_name()}",
           "included by snn_top, fpga_top and the testbenches; re-run the export to change it"],
          ["`ifndef SNN_FIXED_POINT_SVH", "`define SNN_FIXED_POINT_SVH",
           f"`define SNN_DWIDTH {WIDTH}", f"`define SNN_FRAC {FRAC}", f"`define SNN_WWIDTH {WWIDTH}",
           f"`define SNN_CH {CH}", f"`define SNN_NUM_STEPS {NUM_STEPS}", "`endif"])

    test = mnist(False)
    image = test.data[index].numpy().astype(np.uint8)   # raw 0-255 pixels
    label = int(test.targets[index])

    write("image.txt", [f"MNIST test image {index}, label {label}: {DIM}x{DIM} pixels, row-major, 0-255"],
          [f"{p:02x}" for p in image.reshape(-1)])

    for old in EXPORT_DIR.glob("conv_w?.txt"):       # one-digit names from the 3-channel design
        old.unlink()
    for c in range(CH):
        lines = [hexw(w) for w in q["conv_w"][c].reshape(-1)] + [hexw(q["conv_b"][c])]
        write(f"conv_w{c:02d}.txt",
              [f"conv channel {c}: 25 weights (index kh*5+kw, top-left first), then bias at index 25",
               f"{fmt_name()} two's complement"], lines)

    for n in range(NOUT):
        w = q["lin_w"][n].reshape(CH, NPOS)             # [channel, pooled position]
        lines = [hexw([w[c, p] for c in range(CH)], CH) for p in range(NPOS)]
        write(f"lin_w{n}.txt",
              [f"Linear weights for output neuron {n}: line p = pooled position row*{PO}+col",
               f"each line {{channel {CH - 1}, ..., channel 1, channel 0}}, {WWIDTH} bits each, {fmt_name()}"], lines)

    write("lin_b.txt", [f"Linear bias per output neuron, {fmt_name()} two's complement"],
          [hexw(b) for b in q["lin_b"]])

    spikes_in, _ = lfsr_spikes(image, NUM_STEPS)   # first image after power-up
    gstats = {}
    gold = golden(spikes_in, q, gstats)
    flt = float_model_spikes(net, spikes_in)
    gold_counts, flt_counts = gold.sum(0), flt.sum(0)
    gold_pred, flt_pred = int(np.argmax(gold_counts)), int(np.argmax(flt_counts))

    write("expected_spikes.txt",
          [f"golden output spikes, one line per time step ({NUM_STEPS}), bit n = output neuron n"],
          [format(int(sum(int(b) << n for n, b in enumerate(row))), "010b") for row in gold])
    write("expected_counts.txt", ["golden spike count per output neuron, hex"],
          [f"{int(c):02x}" for c in gold_counts])
    write("expected_label.txt", ["label, golden (hardware) prediction, float model prediction"],
          [f"{label:x}", f"{gold_pred:x}", f"{flt_pred:x}"])

    print(f"\nexported test image {index} (label {label}) to {EXPORT_DIR.relative_to(ROOT)}/")
    print(f"  number format: {fmt_name()}, 1.0 = {SCALE}; "
          f"weights saturated: {qstats.get('saturated', 0)}, overflows in this image: {gstats.get('overflow', 0)}")
    print(f"  weight range: conv [{q['conv_w'].min()}, {q['conv_w'].max()}], "
          f"lin [{q['lin_w'].min()}, {q['lin_w'].max()}]")
    print(f"  golden (hardware) counts: {gold_counts.tolist()}  -> prediction {gold_pred}")
    print(f"  float model counts      : {flt_counts.tolist()}  -> prediction {flt_pred}")

    # ---- UART batch: images sent one after another, LFSR carries on between them ----
    if batch:
        imgs, expected = [], []
        state, ok = LFSR_SEED, 0
        for i in range(batch_start, batch_start + batch):
            img = test.data[i].numpy().astype(np.uint8)
            lab = int(test.targets[i])
            s_in, state = lfsr_spikes(img, NUM_STEPS, state)
            g = golden(s_in, q, gstats).sum(0)
            f = float_model_spikes(net, s_in).sum(0)
            gp, fp = int(np.argmax(g)), int(np.argmax(f))
            ok += int(gp == lab)
            imgs += [f"{p:02x}" for p in img.reshape(-1)]
            expected += [f"{i & 0xFF:02x}", f"{lab:02x}", f"{gp:02x}", f"{fp:02x}"] + [f"{int(c):02x}" for c in g]
        write("mnist_count.txt", ["number of images in the UART batch"], [f"{batch:02x}"])
        write("mnist_images.txt", [f"UART batch: MNIST test images {batch_start}..{batch_start + batch - 1}, "
                                   f"784 pixels each, back to back"], imgs)
        write("mnist_expected.txt", ["14 lines per image: test index (low byte), label, golden prediction, "
                                     "float prediction, golden spike counts of neurons 0..9"], expected)
        print(f"  UART batch: test images {batch_start}..{batch_start + batch - 1}, "
              f"golden model correct on {ok}/{batch}, overflows so far {gstats.get('overflow', 0)}")

    if golden_eval:
        ok_g = ok_f = 0
        for i in range(golden_eval):
            img = test.data[i].numpy().astype(np.uint8)
            s_in, _ = lfsr_spikes(img, NUM_STEPS)
            ok_g += int(np.argmax(golden(s_in, q).sum(0)) == int(test.targets[i]))
            ok_f += int(np.argmax(float_model_spikes(net, s_in).sum(0)) == int(test.targets[i]))
        print(f"  first {golden_eval} test images: golden {100 * ok_g / golden_eval:.1f}%, "
              f"float {100 * ok_f / golden_eval:.1f}% correct")


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--index", type=int, default=0, help="MNIST test image to export (default 0)")
    ap.add_argument("--retrain", action="store_true", help="train even if saved weights exist")
    ap.add_argument("--epochs", type=int, default=4)
    ap.add_argument("--batch", type=int, default=10,
                    help="images in the UART test batch (default 10, 0 = skip)")
    ap.add_argument("--batch-start", type=int, default=0, help="first test image of the batch (default 0)")
    ap.add_argument("--width", type=int, default=12, help="datapath bits: sums and voltages (default 12)")
    ap.add_argument("--frac", type=int, default=4, help="fractional bits (default 4: Q8.4 at 12 bits)")
    ap.add_argument("--wwidth", type=int, default=4,
                    help="stored weight/bias bits (default 4; 0 = narrowest width that holds every weight exactly)")
    ap.add_argument("--golden-eval", type=int, default=100,
                    help="also score golden vs float on the first N test images (0 = skip)")
    args = ap.parse_args()
    set_format(args.width, args.frac)

    torch.manual_seed(0)
    if WEIGHTS_PT.exists() and not args.retrain:
        net = build_net()
        net.load_state_dict(torch.load(WEIGHTS_PT))
        print(f"loaded weights from {WEIGHTS_PT.relative_to(ROOT)}")
    else:
        net = train(args.epochs)
    net.eval()
    set_format(args.width, args.frac, args.wwidth or min_wwidth(net))
    export(net, args.index, args.golden_eval, args.batch, args.batch_start)


if __name__ == "__main__":
    main()
