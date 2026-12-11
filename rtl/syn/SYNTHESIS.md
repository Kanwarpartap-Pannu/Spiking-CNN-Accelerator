# Synthesis log: `fpga_top` on the DE10-Lite (Intel MAX 10) with Yosys

Open-source synthesis of the spiking CNN accelerator, done on macOS (Apple
Silicon) before moving to Quartus for place-and-route. Every number below comes
from a Yosys run and can be regenerated with the commands in
[Reproducing the results](#reproducing-the-results). Older numbers are kept in
the history tables so each change can be traced.

## Where it stands

Current design: **c16-p** — Conv2d(1→16, 5×5) → Leaky → 2×2 OR-pool → Linear(2,304→10)
→ Leaky, **2 time steps**, Q8.4 fixed point (12-bit datapath) with 4-bit stored weights.

| | Now | 10M50 capacity | Use | Original (c3, 32-bit, 50 steps) | Change |
|---|---|---|---|---|---|
| MNIST accuracy (hardware arithmetic, 10,000 test images) | **96.72%** | | | 92.80% | **+3.9 points** |
| Latency per image (compute, `sys_top_tb`) | **1,589 cycles = 31.8 µs** at 50 MHz | | | 39,219 cycles = 784 µs | **24.7× faster** |
| Logic (4-input LUTs, `fiftyfivenm_lcell_comb`) | **9,610** | 49,760 LEs | ~19% | 11,165 | −14% |
| Registers (`dffeas`) | **3,978** | 49,760 | ~8% | 2,808 | +42% |
| M9K block RAMs | **40** | 182 | ~22% | 100 | −60% |
| Memory bits (after elaboration) | **211,752** | | | 618,400 | −66% |
| Longest register-to-register logic path | **11 LUT levels** | | | 47 | −77% |

- **More accurate, 25× faster and still smaller than the original.** 16 conv filters
  instead of 3 cost area, but they run in parallel on the same pixel stream, so a time
  step still takes one pass over the image (784 cycles). The latency gain comes from
  running 2 time steps instead of 50; the 2×2 pooling and the 4-bit weights keep the
  memory small.
- **It fits easily**: every resource is under a quarter of the 10M50.
- **The deepest path is 11 LUT levels** (the last adder of a conv tree). The 16-input
  accumulator was 25 levels until it was split into two pipeline stages (1 extra cycle
  per time step).
- **Sending the image over UART takes ~68 ms** (784 bytes at 115,200 baud), far more
  than the 32 µs of compute. End-to-end time on the board is set by the UART.
- **Logic depth is not timing.** It counts LUTs in series, with no wire delay and
  no block-RAM delay. Real timing (Fmax) needs place-and-route in Quartus.

## History

Each row is the design after one change, measured with the same scripts. "Change"
is measured against the row above it.

| Step | Format | LUTs | Registers | M9K | Memory bits | Longest path | Accuracy (1,000 images) |
|---|---|---|---|---|---|---|---|
| 1. First full synthesis | Q24.8, 32-bit | 11,165 | 2,808 | 100 | 618,400 | 47 | 92.60% |
| 2. Sequential argmax (fix 7 below) | Q24.8, 32-bit | 12,495 (+12%) | 2,824 (+1%) | 100 | 618,400 | 26 (−45%) | 92.60% |
| 3. Narrow fixed point | Q8.8, 16-bit | not synthesized | | 67 (expected) | 312,336 | | 92.60% |
| 4. Narrow datapath + 4-bit weights | Q8.4, 12-bit; 4-bit weights | 3,580 (−71%) | 1,416 (−50%) | 27 (−73%) | 96,636 (−69% vs step 3) | 10 (−62%) | 92.60% |
| 5. **c16-p network, 2 time steps (now)** | **Q8.4, 12-bit; 4-bit weights** | **9,610 (+168%)** | **3,978 (+181%)** | **40 (+48%)** | **211,752 (+119%)** | **11 (+10%)** | **96.72% (10,000 images)** |

Step 3 was checked in simulation and elaborated in Yosys (memory bits), but not
taken through full synthesis. Its M9K count is the hand calculation from the
Yosys M9K shapes.

Accuracy in steps 1–4 is on the first 1,000 test images. On all 10,000 images, the
step 4 design scores 92.80% (hardware arithmetic), the number step 5 is compared
with. Latency was 39,219 cycles per image in steps 1–4 (50 time steps × 784 cycles,
plus about 20), and is 1,589 cycles in step 5 (2 time steps).

From the original design to now:

| | Original (step 1) | Before the network change (step 4) | Now (step 5) | Change vs original |
|---|---|---|---|---|
| Accuracy (10,000 images, hardware arithmetic) | 92.80% | 92.80% | 96.72% | +3.9 points |
| Latency (cycles per image) | 39,219 | 39,219 | 1,589 | −96% (24.7×) |
| LUTs (flattened) | 11,165 | 3,580 | 9,610 | −1,555 (−14%) |
| LUTs (per-module build, not flattened) | 14,444 (step 2) | 4,775 | 10,801 | −3,643 (−25%) |
| Registers | 2,808 | 1,416 | 3,978 | +1,170 (+42%) |
| M9K | 100 | 27 | 40 | −60 (−60%) |
| Memory bits | 618,400 | 96,636 | 211,752 | −406,648 (−66%) |
| Longest path (LUT levels) | 47 | 10 | 11 | −36 (−77%) |

## Setup

| | |
|---|---|
| Tool | Yosys 0.67+31 (git sha1 22c15a7ec), built-in Verilog/SystemVerilog front end |
| Flow | `synth_intel -family max10` (marked experimental in Yosys) |
| Target | Intel MAX 10 10M50 (DE10-Lite, 50 MHz clock) |
| Top | `fpga_top`, `CLK_FREQ = 50_000_000` (set with `chparam`), `BAUD = 115_200`, `NUM_STEPS = 2` (from `fixed_point.svh`; 50 in steps 1–4), `DIMENSIONS = 28` |
| Network and format | from `rtl/utils/export/fixed_point.svh`: `SNN_CH 16`, `SNN_NUM_STEPS 2`, `SNN_DWIDTH 12`, `SNN_FRAC 4`, `SNN_WWIDTH 4` |
| Derived | `CLKS_PER_BIT = 434` (log: `Parameter \CLKS_PER_BIT = 434`), so the UART bit counter is 9 bits |

Yosys only does synthesis for MAX 10. There is no open-source place-and-route or
bitstream generation for this family, so timing and the final `.sof` come from
Quartus.

## Reproducing the results

The number format comes from the export, so export first, from the repository
root:

```bash
python model/export_rtl.py --index 7     # c16-p, 2 time steps, Q8.4 datapath, 4-bit weights
```

Then, from `rtl/` (logs are ignored by git):

| Script | What it reports | Run time (M1 Pro) |
|---|---|---|
| [`syn/read_design.ys`](read_design.ys) | Shared: reads and elaborates the design (used by the three below) | ~1 s |
| [`syn/fpga_top.ys`](fpga_top.ys) | Resources, flattened (the headline numbers) | ~160 s (35 s for the 3-channel design) |
| [`syn/fpga_top_hier.ys`](fpga_top_hier.ys) | Resources per module (`-noflatten`) | ~110 s (25 s) |
| [`syn/fpga_top_depth.ys`](fpga_top_depth.ys) | Longest logic path, whole design | ~130 s (30 s) |

```bash
yosys -s syn/fpga_top.ys       -l syn/fpga_top.log
yosys -s syn/fpga_top_hier.ys  -l syn/fpga_top_hier.log
yosys -s syn/fpga_top_depth.ys -l syn/fpga_top_depth.log
grep -A30 "Longest topological path" syn/fpga_top_depth.log
```

The flattened run is deterministic (repeated runs give identical counts).

## Number format (chosen on the 3-channel network, steps 3–4)

All values are signed fixed point with `FRAC` fractional bits (1.0 = 2^FRAC,
which is also the neuron threshold).

- **Datapath (`DWIDTH`)**: conv sums, accumulator sums and membrane voltages.
  Arithmetic wraps at `DWIDTH` bits.
- **Stored weights and biases (`WWIDTH`)**: same `FRAC`, sign-extended to
  `DWIDTH` when read, so the arithmetic doesn't change. Weights that don't fit
  are saturated at export.

`model/export_rtl.py` writes the weight files and `fixed_point.svh` together,
so the RTL always matches them. `model/precision_sweep.py` scores the bit-exact
golden model (the same arithmetic as the RTL, including the wrap) on the first
1,000 MNIST test images. The float snnTorch model gets 92.60% on these images.
The tables below are for the original 3-channel network (`c3`, 50 time steps);
the c16-p network was checked in the same Q8.4 / 4-bit format (next section).

### Datapath width (weights at the same width)

`python model/precision_sweep.py` (rows marked with width, accuracy %, and images
in which any value overflowed):

| Fractional bits ↓ / integer bits → | Q8 | Q7 | Q6 | Q5 | Q4 |
|---|---|---|---|---|---|
| .8 | 92.60 (16 b, 0 ovf) | 92.60 (101 ovf) | 92.40 (790) | 81.90 (998) | 32.20 (1000) |
| .7 | 92.60 (15 b, 0) | 92.60 (103) | 92.40 (788) | 81.80 (998) | 32.60 (1000) |
| .6 | 92.80 (14 b, 0) | 92.80 (103) | 92.50 (798) | 81.70 (999) | 32.50 (1000) |
| .5 | 92.90 (13 b, 0) | 92.90 (87) | 92.70 (760) | 83.00 (997) | 32.30 (1000) |
| **.4** | **92.60 (12 b, 0)** | 92.60 (80) | 92.50 (739) | 83.50 (996) | 34.70 (1000) |
| .3 | 92.40 (11 b, 0) | 92.40 (98) | 92.20 (788) | 80.90 (997) | 31.30 (1000) |

The old 32-bit Q24.8 format also scores 92.60%.

- **Integer bits decide it.** The output neurons' voltages reach about ±89, so
  8 integer bits (sign included) are needed to never overflow. With fewer, values
  wrap and accuracy falls to ~82% (Q5) and ~32% (Q4). Q7 and Q6 still score
  about 92.5% despite overflowing, but a wrapped voltage can create false spikes
  (seen in a Q6.4 export), so only non-overflowing formats are used.
- **Fractional bits hardly matter** between 8 and 3. Q8.4 matches the float
  model exactly and was chosen for the datapath.

### Weight width (datapath fixed)

`python model/precision_sweep.py --weights WIDTH:FRAC`:

| Datapath | Weight bits | Accuracy | Weights saturated (of 17,388) | Weight M9K |
|---|---|---|---|---|
| Q8.4 | 6 (lossless) | 92.60 | 0 | 20 |
| Q8.4 | 5 | 92.60 | 9 | 20 |
| **Q8.4** | **4 (chosen)** | **92.60** | **597** | **20** |
| Q8.4 | 3 | 89.10 | 2,920 | 10 |
| Q8.4 | 2 | 8.60 | 6,269 | 10 |
| Q8.5 | 5 | 92.30 | 648 | 20 |
| Q8.5 | 4 | 88.50 | 2,943 | 20 |
| Q8.3 | 3 | 91.70 | 502 | 10 |
| Q8.2 | 3 | 91.80 | 1 | 10 |
| Q8.2 | 2 | 89.40 | 390 | 10 |

At Q8.4, a 4-bit weight covers −0.5 to +0.4375 in steps of 1/16. Clipping the
597 largest weights to that range costs no accuracy. Weights and datapath share
`FRAC`, so it trades weight range against resolution: with 3-bit weights, Q8.2
(range ±1) scores 91.8% but Q8.4 (range ±0.25) only 89.1%. Going from 4- to
3-bit weights would halve the weight M9Ks (20 → 10) for about 0.8% accuracy
(Q8.2), so 4 bits was kept.

## Network choice (step 5)

`model/arch_sweep.py` trains candidate networks the same way (rate-coded input,
Adam lr 5e-3 with cosine decay, 4 epochs, 25 training time steps, beta 0.5) and
scores each on all 10,000 MNIST test images in float and in the hardware's
arithmetic (Q8.4, 4-bit weights; the sweep's integer model agrees with the
bit-exact golden model: 96.0% on the same 300 images, same 597 saturated weights).
`model/hw_estimate.py` scales the per-unit Yosys costs to estimate M9K, LUTs and
cycles per time step. Accuracy below is hardware arithmetic at 50 / 10 time steps.

| Network | 50 steps | 10 steps | M9K (est.) | LUTs (est.) | Cycles per step |
|---|---|---|---|---|---|
| c3 (original network, retrained) | 95.25 | 95.12 | 24 | 4,795 | 784 |
| c8 | 97.11 | 96.69 | 40 | 6,785 | 784 |
| c16 | 97.93 | 97.82 | 79 | 9,969 | 784 |
| c8-p | 97.38 | 97.19 | 20 | 6,945 | 784 |
| **c16-p** | **98.24** | **98.15** | **39** | **10,289** | **784** |
| c32-p | 98.41 | 98.23 | 74 | 16,977 | 784 |
| c64-p | 98.44 | 98.36 | 147 | 30,353 | 784 |
| c16-p-h32 (hidden layer) | 98.49 | 98.30 | 85 | 20,053 | 816 |
| c8-p-c16-p (two conv layers) | 98.10 | 97.77 | 36 | 16,513 | 848 |
| c16-p-c32-p | 98.59 | 98.42 | 70 | 35,825 | 912 |
| c16-p-h128 | 98.80 | 98.65 | 277 (doesn't fit) | 53,845 | 912 |

(`cN` = N 5×5 filters, `p` = 2×2 pool, `hN` = hidden layer of N neurons; all end in
Linear → 10.) Retraining alone took the original 3-channel network from 92.80% to
95.25%; pooling doubles as a memory saving (the Linear layer sees 144 positions
instead of 576).

Latency is set by the number of time steps (784 cycles each), so c16-p was then
checked at fewer steps:

| c16-p, trained at 25 steps | 1 step | **2 steps** | 3 steps | 5 steps |
|---|---|---|---|---|
| float | 93.45 | **96.81** | 97.34 | 97.72 |
| Q8.4, 4-bit weights | 93.07 | **96.72** | 97.36 | 97.80 |

Training at 2 or 3 steps directly was worse (94.73% / 95.67% at 2 steps). With the
hardware's LFSR input instead of random spikes, the golden model scores 95.40% on
the first 2,000 test images, against 95.85% with random spikes on the same images
(these images are harder than average; 2-step results vary by about half a point
with the input spikes).

## What is synthesized

The full design, `fpga_top`: UART receiver and transmitter, `sys_top` (control
FSM, image buffer, spike counters, prediction) and `snn_top`: spike encoder,
sliding window, **16 conv units with leaky neurons sharing one voltage memory,
the 2×2 spike pool (`spike_pool`), and the Linear layer with 10 two-stage
accumulators** and 10 output neurons.

| After elaboration (`script syn/read_design.ys; stat`) | Original | Step 4 | Now |
|---|---|---|---|
| Memories | 18 | 18 | 30 (16 conv filters, 10 weight memories, voltages, bias, image, pool row) |
| Memory bits | 618,400 | 96,636 | 211,752 |

Parameterised modules become separate copies only when their parameters differ:

| Module | Instances | Copies after elaboration | Why |
|---|---|---|---|
| `conv` | 16 (was 3) | 16 | each has its own `FILE_PATH` (filter weights) |
| `weight_mem` | 10 | 10 | each has its own `lin_w<i>.txt` |
| `neuron_mem` | 1 (was 3) | 1 | one 192-bit-wide memory for all 16 channels |
| `lky_neuron` | 26 (was 13) | 1 | identical parameters |
| `accumulator` | 10 | 1 | identical parameters |
| `spike_pool` | 1 (new) | 1 | |

## Resources

### Totals (flattened, `syn/fpga_top.ys`)

```
13639 cells
   40   $__M9K_ALTSYNCRAM_SINGLEPORT_FULL
   11   $not
 3978   dffeas
 9610   fiftyfivenm_lcell_comb
```

Step 4 for comparison: 5,025 cells, 27 M9K, 2 `$not`, 1,416 `dffeas`, 3,580 LUTs.
The `$not` cells are inverters Quartus absorbs into LUTs.

### Block RAM: what became an M9K

From the `MEMORY_BRAM` section of the log. Rule 1.4 is the 1K×8 shape of
`+/intel/common/brams_m9k.txt`; rule 1.8 is 256×32.

| Memory | Now: size → shape → M9K | Step 4 | Original | Change vs step 4 |
|---|---|---|---|---|
| `weight_mem` ×10 (Linear weights) | 145 × 64 (16 channels × 4 bits) → 256×32 (2 wide × 1 deep) → **2 each, 20** | 577 × 12 → 2 each, 20 | 577 × 96 → 9 each, 90 | 0 |
| `neuron_mem` (conv voltages, all channels) | 577 × 192 (16 × 12 bits) → 256×32 (6 wide × 3 deep) → **18** | 3 × (577 × 12) → 6 | 3 × (577 × 32) → 9 | +12 |
| `spike_pool.row_buf` | 12 × 16 → **1** (2% used) | — | — | +1 |
| `pixel_mem` (image buffer) | 784 × 8 → 1K×8 → **1** | 1 | 1 | 0 |
| `conv.filter_stored` ×16, `snn_top.lin_bias_w` | not RAMs: `No acceptable bram resources found` | same | same | 0 |
| **Total** | **40** | **27** | **100** | **+13** |

- **Pooling kept the Linear weights at 20 M9K** even with 16 channels: each memory
  holds 144 positions instead of 576, so its 64-bit words fit 2 blocks.
- **The voltage memory is stacked 3 deep** (577 entries in 256-deep blocks). That
  needs a 3-to-1 multiplexer on its 192 output bits: the 392 LUTs in
  `neuron_mem`. The 1K×8 shape would avoid it at 24 blocks instead of 18.
- **The pool's 12-entry row buffer was put in an M9K.** It would fit in 192
  registers; a `ramstyle` attribute or a register array would free the block.
- The filter weights and the Linear bias become constants in the logic.

### Per module (`syn/fpga_top_hier.ys`)

| Module | Copies | LUTs now | LUTs step 4 | Registers now | Registers step 4 | M9K now (step 4) |
|---|---|---|---|---|---|---|
| `conv` | 16 (3) | **3,865** (198–275 each) | 738 | 4,131 | 802 | |
| `accumulator` | 10 | **3,080** (308 each) | 1,680 (168 each) | 610 | 120 | |
| `lky_neuron` | 26 (13) | **1,352** (52 each) | 676 | 0 | 0 | |
| `snn_top` (own logic) | 1 | 698 | 389 | 365 | 196 | |
| `sliding_window` | 1 | 545 | 542 | 160 | 160 | |
| `sys_top` (own logic) | 1 | 405 | 409 | 145 | 145 | |
| `neuron_mem` | 1 (3) | 392 | 0 | 2 | 0 | 18 (6) |
| `fpga_top` (own logic) | 1 | 184 | 184 | 100 | 100 | |
| `spike_pool` | 1 (new) | 121 | — | 73 | — | 1 |
| `uart_rx` | 1 | 86 | 83 | 35 | 35 | |
| `uart_tx` | 1 | 62 | 63 | 24 | 24 | |
| `spike_encoder` | 1 | 11 | 11 | 16 | 16 | |
| `weight_mem` | 10 | 0 | 0 | 0 | 0 | 20 (20) |
| `pixel_mem` | 1 | 0 | 0 | 0 | 0 | 1 (1) |
| **Total (not flattened)** | | **10,801** | **4,775** | **5,661** | **1,598** | **40 (27)** |

The original 32-bit design totalled 14,444 LUTs and 3,048 registers here.

- **The conv units are now the largest block** (16 × ~240 LUTs and ~260 registers:
  each is a 4-stage pipelined 25-input adder tree).
- **Each accumulator grew from 168 to 308 LUTs** for 16 inputs instead of 3, plus
  49 registers for its pipeline stage (four registered 12-bit partial sums).
- Yosys's MAX 10 flow builds adders from LUTs only and doesn't use the MAX 10
  carry chain. Quartus will, so its counts for arithmetic should be lower.

## Logic depth (critical path)

### Whole design (`syn/fpga_top_depth.ys`)

```
Longest topological path in fpga_top (length=11):
    0: \sys.snn.gen_conv[12].conv_u.res_four[0] [1]
   ff: \sys.snn.gen_conv[12].conv_u.result [11]
```

The last adder stage of a conv tree (`res_four[0] + res_four[1]`, 12 bits).

| History | Longest path | Where |
|---|---|---|
| Step 1 (32-bit) | 47 | `sys_top` argmax: `spk_count → prediction → led_pred` (9 comparators in series) |
| Step 2 (32-bit) | 26 | `conv_2` last adder stage, one 32-bit ripple add |
| Step 4 (12-bit, 4-bit weights) | 10 | output neuron: `accum1.sum → lky_f → spk_out_lky_f` |
| Step 5, before pipelining | 25 | `accum1.weights → accum1.sum`: all 16 spike-gated weights and the running sum in one cycle |
| **Now (step 5, accumulator pipelined)** | **11** | conv last adder stage: `res_four[0] → result` |

**The accumulator pipeline.** With 16 inputs, the accumulator's single-cycle sum
became the longest path (25 levels). It now has two stages: four 4-input partial
sums are registered, then added into the running sum. `snn_top` raises `ts_done`
one cycle later to match. It costs 1 cycle per time step (1,588 → 1,589 cycles per
image) and 49 registers per accumulator.

### Per module (generic `synth -lut 4`, same 4-input LUT mapping)

| Module | Longest path | From → to | LUTs | Registers |
|---|---|---|---|---|
| `accumulator` (16 inputs, pipelined) | **12** | `part_q[0][4]` → `sum[11]` | 255 | 37 |
| `spike_pool` (OUT 24, 16 channels) | **4** | `row_buf[0][15]` → `row_buf[0][15]` | 226 | 252 |
| `lky_neuron` (DWIDTH 12, THRESH 16) | 9 | `volt_in[9]` → output | 54 | 0 |
| `conv` (DWIDTH 12, WWIDTH 4) | 8 | `res_two[0][0]` → `res_three[0][10]` | 205 | 210 |
| `uart_tx` | 3 | `cnt[9]` → `frame[2]` | 40 | 25 |

Step 4's 3-input accumulator was 12 levels (146 LUTs) and its 32-bit version 25.
`lky_neuron`, `conv` and `uart_tx` are unchanged since step 4 (`conv` was measured
on channel 0's weights).

Commands (from `rtl/`):

```bash
yosys -p "read_verilog -defer -sv design/accumulator.sv; chparam -set DWIDTH 12 -set WWIDTH 4 -set NUM_IN 16 accumulator; synth -top accumulator -lut 4; ltp -noff; stat"
yosys -p "read_verilog -defer -sv design/spike_pool.sv; synth -top spike_pool -lut 4; ltp -noff; stat"
yosys -p "read_verilog -defer -sv design/lky_neuron.sv; chparam -set DWIDTH 12 -set THRESH 16 lky_neuron; synth -top lky_neuron -lut 4; ltp -noff; stat"
yosys -p 'read_verilog -defer -sv design/conv.sv; chparam -set DWIDTH 12 -set WWIDTH 4 -set FILE_PATH "utils/export/conv_w00.txt" conv; synth -top conv -lut 4; ltp -noff; stat'
yosys -p "read_verilog -sv design/uart_tx.sv; synth -top uart_tx -lut 4; ltp -noff; stat"
```

The conv neurons' path runs from the voltage M9K read, through the neuron, back
into an M9K write. M9K clock-to-output and setup times are slow, so that path may
be the real critical one after place-and-route even though it has fewer LUT levels.

### The argmax fix (step 1 → 2)

The original prediction logic was a combinational loop where each comparison
depended on the previous winner:

```systemverilog
for (int i=1; i<10; i++)
    if (spk_count[i] > spk_count[prediction]) prediction = 4'(i);
```

That is 9 comparators and 9 multiplexers in series in one cycle (47 levels). It
was replaced by an `ARGMAX` state in `sys_top` that compares one neuron per
cycle for 10 cycles after the last time step. It costs 10 cycles per image and 16
registers. The tie rule is unchanged (lowest index wins, all-zero counts give 0).
`sys_top`'s own logic fell from 736 to 407 LUTs.

## Latency

Measured in `sys_top_tb` (`latency:` line), from `start` to `done`:

| | Time steps | Cycles per image | At 50 MHz |
|---|---|---|---|
| Steps 1–4 | 50 | 39,219 | 784 µs |
| Step 5, before the accumulator pipeline | 2 | 1,588 | 31.8 µs |
| **Now** | **2** | **1,589** | **31.8 µs** |

Each time step is one pass of the 784 pixels (one per clock); the rest is the
pipeline drain, the accumulator stage, the output neurons and the 10-cycle argmax.
More conv filters don't add cycles: they work in parallel on the same window.

## Issues found and resolved

In the order they came up.

| # | Symptom | Cause | Resolution |
|---|---|---|---|
| 1 | `design/conv.sv:28: ERROR: Can not open file 'weights.txt' for $readmemh` | `read_verilog` elaborates each module right away with its **default** parameters, so `initial $readmemh` ran on `conv`'s default path. | `read_verilog -defer`: parse only, elaborate in `hierarchy` with the parameters each instance passes. (Script) |
| 2 | `design/sys_top.sv:35: ERROR: syntax error, unexpected '['` | Yosys's built-in parser does not support unpacked-array ports (`output logic [7:0] spk_count [10]`). | `spk_count` changed to a packed port, `logic [9:0][STEP_W-1:0]`, in `sys_top.sv`, `fpga_top.sv` and `tb/sys_top_tb.sv`. (RTL) |
| 3 | `ERROR: Assert 'modules_.count(module->name) == 0' failed in kernel/rtlil.cc:1231` | Yosys 0.67 bug: `hierarchy -chparam` together with `-defer`. | `chparam -set CLK_FREQ 50000000 fpga_top` **before** `hierarchy`. (Script) |
| 4 | `ERROR: Width mismatch between wire (32 bits) and port (10 bits) for implicit port connection 'wr_addr'` | `snn_top`'s `rd_addr`, `wr_addr` and `rd_addr_w` were 32 bits but the memory ports are 10 bits, connected with `.*`, which must match exactly. Verilator had been reporting it as `WIDTHTRUNC` warnings. | `localparam MEM_AW = $clog2(NUM_WINDOWS)`; the address signals are now `MEM_AW` bits with explicit casts. (RTL) |
| 5 | `brams_map_m9k.v:1: ERROR: Can't find object for defparam 'INIT'!` | Yosys MAX 10 bug: the M9K rules accept initialised memories (`init 1`) but the M9K mapping file has no `INIT` parameter. | Run `synth_intel` in two halves around a hand-run `memory_bram`, skipping the broken mapping. M9Ks stay as `$__M9K_ALTSYNCRAM_SINGLEPORT_FULL` cells, enough to count them. (Script) |
| 6 | `ltp -noff` on the final netlist: `Warning: Detected loop at ...` | To Yosys, `dffeas` is a library cell, not a flip-flop. | `syn/fpga_top_depth.ys` stops before flip-flop mapping, maps with `abc -lut 4`, then runs `ltp -noff`. (Script) |
| 7 | 47-level path `spk_count → prediction → led_pred` | Combinational argmax with a serial dependency chain. | Sequential `ARGMAX` state in `sys_top`. (RTL) |
| 8 | (found while narrowing the data) `snn_top`'s `DWIDTH` had no effect on its submodules | `conv`, `lky_neuron`, `neuron_mem` and `accumulator` were instantiated without `.DWIDTH(...)`, so each used its own default of 32. The threshold was a fixed 256 in `lky_neuron`. | `snn_top` now passes `DWIDTH` to every submodule and `THRESH = 1 << FRAC` to every neuron; the format comes from `fixed_point.svh`. (RTL) |
| 9 | 25-level path `accum1.weights → accum1.sum` after the move to 16 channels | The accumulator added 16 spike-gated weights and its running sum in one cycle. | Two-stage accumulator (registered 4-input partial sums); `ts_done` one cycle later. 25 → 12 levels in the module, 11 for the whole design. (RTL) |

## Warnings in the resource run (all understood)

From `syn/fpga_top.log`: `Warnings: 1260 unique messages, 1340 total` (297 in
step 4, 3,208 in the original).

| Count | Warning | Meaning |
|---|---|---|
| 1,240 | `Wire ... is used but has no driver` (all on M9K read data: `weight_mem` / `neuron_mem` `rd_data`, the pool row buffer, `pix_mem.pixel_out`) | A side effect of workaround 5. Cell types starting with `$` are treated as Yosys internal cells, so the final `check` pass does not know the M9K boxes drive their outputs. The wires are still used, so the logic after each RAM is intact. More than before because the voltage and weight words are wider (192 and 64 bits). |
| 99 | `Replacing memory \X with list of registers` (conv `res_*` and `filter_weights` in 16 units, `part`/`part_q`, `lin_bias`, `resp`, `spk_mem`, `volt_lky_f_mem`, …) | Unpacked arrays read at constant indices, several at once. They are meant to be registers or wires, not RAMs. |
| 1 | `Feature 'synth_intel' is experimental` | As stated. |

## Verification

The simulations were rerun after every RTL change. The current design (c16-p,
2 time steps, Q8.4, 4-bit weights):

| Test | Result |
|---|---|
| `make run` (`sys_top_tb`, MNIST image 7, 2 steps, golden model compared every step) | `RESULT: PASS, 0 error(s)`, `golden model match: 2 of 2 time steps, spike for spike`, `MNIST label 9, RTL predicted 9, golden model predicted 9`, `latency: 1589 clock cycles` |
| `make run TOP=snn_top_tb` | `RESULT: PASS, 0 error(s)` |
| `make uart` (`fpga_top_tb`, 10 MNIST images over UART, RTL compared with golden model) | `RESULT: PASS, 0 error(s)`, `RTL correct on 10/10 (matches the label)` |
| `make uart` with a 100-image batch (`export_rtl.py --batch 100`) | `RESULT: PASS, 0 error(s)`, `RTL correct on 97/100`: every spike count matches the golden model |

Earlier configurations, checked the same way:

| Configuration | Notes |
|---|---|
| c3, Q8.8 16-bit | golden outputs byte-identical to the 32-bit design |
| c3, Q8.4 12-bit; 6-bit (lossless) weights | golden outputs byte-identical to Q8.4 with 12-bit weights |
| c3, Q8.4 12-bit; Q8.3 11-bit | |
| c3, Q6.4 10-bit | 188 wrapped values in the UART batch; the RTL still matched the golden model, which confirms that the golden model's overflow behaviour matches the hardware |
| c3, Q8.2 10-bit; 3-bit weights | |
| c3, Q8.4; 4-bit weights, 50 steps | PASS on all three; UART 9/10 |

## Caveats

- **Yosys LUT counts are pessimistic for arithmetic.** There's no carry chain, and
  synchronous resets go into LUTs. Yosys's MAX 10 register keeps only clock
  enable and asynchronous clear, while this design uses synchronous resets.
  Expect Quartus to report fewer LEs.
- **Flattened LUT totals can move in ways the RTL change doesn't explain.**
  After the argmax fix, `sys_top`'s own logic fell from 736 to 407 LUTs, yet the
  flattened total rose from 11,165 to 12,495. Both runs are repeatable, so this
  is ABC's global mapping reacting to the changed netlist. Treat flattened LUT
  totals as ±10% estimates until Quartus confirms them.
- **Logic depth is not delay.** Only the Quartus Timing Analyzer can confirm
  the clock frequency.
- **2-step accuracy is noisy.** Each pixel gets only 2 random samples, so results
  move by about half a point with the input spikes, and ties between output
  neurons are common (105 of the first 2,000 images); the lowest index wins a tie.
- **Accuracy is for this trained network.** 8 integer bits keep the measured
  voltages from overflowing, and 4-bit weights hold because most weights are
  small (292 of 23,466 c16-p weights saturate). A retrained network should be
  re-checked with `model/arch_sweep.py` or `model/precision_sweep.py`.

## Next steps

1. **Quartus place-and-route** for the 10M50DAF484C7G. Write an `.sdc` file
   (`create_clock -period 20 [get_ports clk]` and constraints for the UART and
   reset inputs), and get Fmax and the post-fit critical path. Compare its LE,
   register and M9K counts with this report.
2. **End-to-end time is set by the UART** (~68 ms per image at 115,200 baud, against
   32 µs of compute): a faster baud rate would be the next latency gain on the board.
3. Possible further savings or gains:
   - break output-neuron ties with the membrane voltage instead of the lowest
     index (could recover some 2-step accuracy; not yet measured);
   - keep the pool row buffer in registers (frees 1 M9K);
   - 3 time steps would give about +0.6 points (97.36%) for 784 more cycles.

## Appendix: the synthesis passes, step by step (`uart_tx`)

Run by hand on `design/uart_tx.sv` with its default `CLKS_PER_BIT = 868`,
before the full design, to see what each pass does. (`uart_tx` does not depend
on the number format.)

| Step | Commands | Result |
|---|---|---|
| Read | `read_verilog -sv design/uart_tx.sv; hierarchy -check -top uart_tx; stat` | 1 process; 7 cells: 2 `$add`, 2 `$eq`, 3 `$logic_not` |
| `proc` | `proc; stat` | 5 `$dff` (busy 1, tx 1, frame 10, nbit 4, cnt 10 bits = 26 bits), 20 `$mux` |
| `opt` / `fsm` / `memory` | `opt; fsm; memory; opt; stat` | 3 `$sdffe` (cnt, frame, nbit), 2 `$sdff` (tx: always assigned; busy: hold paths folded to constants by `opt_muxtree`), `$mux` 20 → 14; no FSM, no memory |
| `techmap` | `techmap; opt; stat` | 26 single-bit registers: 14 `$_SDFFE_PN0P_`, 10 `$_SDFFE_PN1P_`, 1 `$_SDFF_PN0_`, 1 `$_SDFF_PN1_` |
| `abc` | `abc -lut 4; opt_clean; stat` | 43 `$lut` |
| MAX 10 | `synth_intel -family max10 -top uart_tx; stat` | 25 `dffeas` (`frame[9]` is always 1, so it is removed), 62 `fiftyfivenm_lcell_comb` (the synchronous reset now goes into the LUTs), 1 `$not` |
