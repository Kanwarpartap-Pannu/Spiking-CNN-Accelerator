#!/usr/bin/env python
"""Accuracy of the bit-exact golden model (= the RTL) for different fixed-point formats.

For each format Q<int>.<frac> (WIDTH = int + frac bits), the trained weights are
quantized, every value in the datapath wraps at WIDTH bits like the hardware,
and the golden model is scored on the first N MNIST test images. The input
spikes do not depend on the format, so they are generated once and reused.

    python model/precision_sweep.py                    # default grid, 1000 images
    python model/precision_sweep.py --images 200       # quicker
    python model/precision_sweep.py --formats 16:8 12:6 10:5
    python model/precision_sweep.py --formats 12:4:6 12:4:5    # WIDTH:FRAC:WWIDTH
    python model/precision_sweep.py --weights 12:4             # Q8.4 datapath, weight bits
                                                               # from lossless down to 2

Columns:
    acc       golden-model accuracy (what the RTL would get)
    wbits     stored weight/bias bits (WWIDTH; equal to width unless given)
    sat       weights/biases that did not fit and were saturated at export
    ovf_img   test images in which any sum or voltage wrapped (overflowed)
    M9K       M9K blocks for the 10 linear-weight memories (145 x 16*WWIDTH each),
              using the best Yosys MAX 10 M9K shape
"""

import argparse
import math

import numpy as np
import torch

import export_rtl as E

# M9K shapes Yosys can use (depth, width), from +/intel/common/brams_m9k.txt
M9K_SHAPES = [(8192, 1), (4096, 2), (2048, 4), (1024, 8), (1024, 9),
              (512, 16), (512, 18), (256, 32), (256, 36)]


def m9k_blocks(depth, width):
    return min(math.ceil(width / w) * math.ceil(depth / d) for d, w in M9K_SHAPES)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--images", type=int, default=1000, help="test images to score (default 1000)")
    ap.add_argument("--formats", nargs="*", default=None,
                    help="WIDTH:FRAC or WIDTH:FRAC:WWIDTH (default: a grid of int bits 4..8 x frac bits 3..8, plus 32:8)")
    ap.add_argument("--weights", default=None, metavar="WIDTH:FRAC",
                    help="fix the datapath format and sweep the weight width from lossless down to 2 bits")
    args = ap.parse_args()

    net = E.build_net()
    net.load_state_dict(torch.load(E.WEIGHTS_PT))
    net.eval()

    if args.weights:
        width, frac = (int(x) for x in args.weights.split(":"))
        E.set_format(width, frac)
        formats = [(width, frac, ww) for ww in range(E.min_wwidth(net), 1, -1)]
    elif args.formats:
        formats = [tuple(int(x) for x in f.split(":")) for f in args.formats]
    else:
        formats = [(32, 8)] + [(i + f, f) for f in (8, 7, 6, 5, 4, 3) for i in (8, 7, 6, 5, 4)]
    formats = [f if len(f) == 3 else (f[0], f[1], f[0]) for f in formats]

    test = E.mnist(False)
    n = args.images

    print(f"input spikes and float model for {n} test images ...", flush=True)
    labels = test.targets[:n].numpy()
    spikes, flt_ok = [], 0
    for i in range(n):
        s, _ = E.lfsr_spikes(test.data[i].numpy().astype(np.uint8), E.NUM_STEPS)
        spikes.append(s)
        flt_ok += int(np.argmax(E.float_model_spikes(net, s).sum(0)) == labels[i])
    print(f"float snnTorch model: {100 * flt_ok / n:.2f}%\n")

    print(f"{'format':>8} {'width':>5} {'frac':>4} {'wbits':>5} {'acc %':>7} {'sat':>5} {'ovf_img':>7} {'M9K':>4}")
    for width, frac, wwidth in formats:
        E.set_format(width, frac, wwidth)
        qs = {}
        q = E.quantize_net(net, qs)
        ok = ovf_img = 0
        for i in range(n):
            gs = {}
            ok += int(np.argmax(E.golden(spikes[i], q, gs).sum(0)) == labels[i])
            ovf_img += int(gs.get("overflow", 0) > 0)
        print(f"{'Q%d.%d' % (width - frac, frac):>8} {width:>5} {frac:>4} {wwidth:>5} {100 * ok / n:>7.2f} "
              f"{qs.get('saturated', 0):>5} {ovf_img:>7} {10 * m9k_blocks(E.NPOS + 1, E.CH * wwidth):>4}",
              flush=True)


if __name__ == "__main__":
    main()
