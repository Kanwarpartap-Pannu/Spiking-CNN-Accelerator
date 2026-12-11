#!/usr/bin/env python
"""
First-order hardware estimate for an architecture string (see arch_sweep.py):
M9K blocks, LUTs and latency on the DE10-Lite (MAX 10 10M50: 182 M9K, 49,760 LEs).

It assumes the current design style and scales the per-unit costs measured with
Yosys for the Q8.4 / 4-bit-weight design (rtl/syn/SYNTHESIS.md):
  - pixels stream in at 1 per clock: 784 cycles per time step
  - every conv filter is its own unit, all fed by the one sliding window, so more
    filters cost area but no cycles
  - each linear layer neuron has its own accumulator and weight memory and adds
    one input position (all channels at once) per cycle, in step with the stream
  - per-unit costs: conv unit 246 LUTs + 267 registers, lky_neuron 52 LUTs,
    accumulator 140 + 10 * inputs LUTs, control/UART/window 1,681 LUTs
  - memories: Yosys M9K shapes; conv voltages 12 bits, weights 4 bits

Latency per time step = 784 cycles plus what can't overlap with the stream:
  - a hidden layer H feeds the output layer one hidden neuron per cycle: +H
  - a second conv layer on the pooled map processes one input channel per cycle
    for each output position; the last row of positions is only ready when the
    stream ends: +(row width * input channels)
"""

import argparse
import json
import math
from pathlib import Path

import arch_sweep as A

M9K_SHAPES = [(8192, 1), (4096, 2), (2048, 4), (1024, 8), (1024, 9),
              (512, 16), (512, 18), (256, 32), (256, 36)]
M9K_TOTAL, LE_TOTAL = 182, 49760
DW, WW = 12, 4
PIX = 784
CTRL_LUTS = 1681
CONV_LUTS, CONV_REGS, LKY_LUTS = 246, 267, 52


def m9k(depth, width):
    if depth <= 0 or width <= 0:
        return 0
    return min(math.ceil(width / w) * math.ceil(depth / d) for d, w in M9K_SHAPES)


def acc_luts(inputs):
    return 140 + 10 * inputs


def estimate(arch):
    layers = A.parse(arch)
    ch, dim = 1, 28
    m = luts = regs = 0
    extra = 0          # cycles per time step beyond the pixel stream
    notes = []
    conv_idx = 0
    flat_pos = None    # positions feeding the first linear layer
    fan = None         # inputs per position (channels) for the first linear layer
    prev = None        # neurons in the previous linear layer
    for kind, a in layers:
        if kind == "c":
            n, k = a
            out = dim - k + 1
            if conv_idx == 0:
                luts += n * (CONV_LUTS * (k * k) / 25 + LKY_LUTS)
                regs += n * CONV_REGS
                m += m9k(out * out + 1, DW * n)            # one wide voltage memory, all channels
            else:
                # time-multiplexed over the input channels: each output channel is a
                # 25-input spike-gated adder whose weights are picked by input channel
                luts += n * (CONV_LUTS + k * k * WW * ch / 4 + LKY_LUTS) + ch * k * dim  # + spike line buffers
                m += m9k(out * out + 1, DW * n)
                extra += out * ch
                notes.append(f"conv{conv_idx + 1}: +{out * ch} cyc/step tail")
            conv_idx += 1
            ch, dim = n, out
        elif kind == "p":
            luts += ch * 20
            regs += ch * dim                                 # one row of spikes to OR with the next
            dim //= 2
        elif kind == "h":
            if prev is None:
                flat_pos, fan = dim * dim, ch
                luts += a * (acc_luts(fan) + LKY_LUTS)
                m += a * m9k(flat_pos + 1, WW * fan)
            else:
                luts += a * (acc_luts(1) + LKY_LUTS)
                m += m9k(prev, WW * a)
                extra += prev
            prev = a
    if prev is None:
        flat_pos, fan = dim * dim, ch
        luts += 10 * (acc_luts(fan) + LKY_LUTS)
        m += 10 * m9k(flat_pos + 1, WW * fan)
    else:
        luts += 10 * (acc_luts(1) + LKY_LUTS)
        m += m9k(prev, WW * 10)
        extra += prev
        notes.append(f"output layer: +{prev} cyc/step")
    m += 1                                                   # image buffer
    luts += CTRL_LUTS
    return {"m9k": int(m), "luts": int(luts), "regs": int(regs + 1000),
            "cyc_step": PIX + extra, "fits": m <= M9K_TOTAL and luts <= 0.8 * LE_TOTAL,
            "notes": "; ".join(notes)}


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--results", default=str(A.OUT_DIR / "results.jsonl"))
    ap.add_argument("--fmt", default="Q8.4w4", help="fixed-point column to show (default Q8.4w4)")
    args = ap.parse_args()
    rows = [json.loads(l) for l in Path(args.results).read_text().splitlines() if l.strip()]
    steps = sorted({int(k.split("@")[1]) for r in rows for k in r if k.startswith("float@")})
    hdr = f"{'arch':<16} {'ep':>2} " + " ".join(f"{'flt@' + str(s):>7} {'fix@' + str(s):>7}" for s in steps)
    print(hdr + f" {'M9K':>5} {'LUTs':>6} {'cyc/step':>8}  fits  notes")
    for r in rows:
        e = estimate(r["arch"])
        acc = " ".join(f"{r.get(f'float@{s}', float('nan')):>7.2f} {r.get(f'{args.fmt}@{s}', float('nan')):>7.2f}"
                       for s in steps)
        print(f"{r['arch']:<16} {r['epochs']:>2} {acc} {e['m9k']:>5} {e['luts']:>6} {e['cyc_step']:>8}  "
              f"{'yes' if e['fits'] else 'NO ':<4}  {e['notes']}")


if __name__ == "__main__":
    main()
