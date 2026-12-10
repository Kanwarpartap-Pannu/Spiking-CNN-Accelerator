# Synthesis log: `fpga_top` on the DE10-Lite (Intel MAX 10) with Yosys

Open-source synthesis of the spiking CNN accelerator, done on macOS (Apple
Silicon) before moving to Quartus for place-and-route. Every number below comes
from a Yosys run and can be regenerated with the commands in
[Reproducing the results](#reproducing-the-results). Older numbers are kept in
the history tables so each change can be traced.

## Where it stands

Current design: **Q8.4 fixed point (12-bit datapath) with 4-bit stored weights.**

| | Now | 10M50 capacity | Use | Original (32-bit) | Change |
|---|---|---|---|---|---|
| Logic (4-input LUTs, `fiftyfivenm_lcell_comb`) | **3,580** | 49,760 LEs | ~7% | 11,165 | **−68%** |
| Registers (`dffeas`) | **1,416** | 49,760 | ~3% | 2,808 | **−50%** |
| M9K block RAMs | **27** | 182 | ~15% | 100 | **−73%** |
| Memory bits (after elaboration) | **96,636** | | | 618,400 | **−84%** |
| Longest register-to-register logic path | **10 LUT levels** | | | 47 | **−79%** |
| MNIST accuracy (golden model = RTL, 1,000 test images) | **92.60%** | | | 92.60% | **no change** |

- **It fits** the 10M50 easily; every resource is under 15%.
- **The deepest path is now 10 LUT levels**: an output neuron's accumulator sum
  through its leaky neuron to the spike register. At very roughly 0.7–1 ns per
  level, that's about 7–10 ns, well inside the 20 ns period at 50 MHz, even with
  Yosys's LUT-only adders.
- **Accuracy is unchanged.** At every step the RTL matched the bit-exact golden
  model spike for spike, and the golden model's accuracy stayed at the float
  model's 92.60%.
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
| 4. **Narrow datapath + 4-bit weights (now)** | **Q8.4, 12-bit; 4-bit weights** | **3,580 (−71%)** | **1,416 (−50%)** | **27 (−73%)** | **96,636 (−69% vs step 3)** | **10 (−62%)** | **92.60%** |

Step 3 was checked in simulation and elaborated in Yosys (memory bits), but not
taken through full synthesis. Its M9K count is the hand calculation from the
Yosys M9K shapes.

From the original design to now:

| | Original | Now | Change |
|---|---|---|---|
| LUTs (flattened) | 11,165 | 3,580 | −7,585 (−68%) |
| LUTs (per-module build, not flattened) | 14,444 (step 2) | 4,775 | −9,669 (−67%) |
| Registers | 2,808 | 1,416 | −1,392 (−50%) |
| M9K | 100 | 27 | −73 (−73%) |
| Memory bits | 618,400 | 96,636 | −521,764 (−84%) |
| Longest path (LUT levels) | 47 | 10 | −37 (−79%) |
| Accuracy | 92.60% | 92.60% | none |

## Setup

| | |
|---|---|
| Tool | Yosys 0.67+31 (git sha1 22c15a7ec), built-in Verilog/SystemVerilog front end |
| Flow | `synth_intel -family max10` (marked experimental in Yosys) |
| Target | Intel MAX 10 10M50 (DE10-Lite, 50 MHz clock) |
| Top | `fpga_top`, `CLK_FREQ = 50_000_000` (set with `chparam`), `BAUD = 115_200`, `NUM_STEPS = 50`, `DIMENSIONS = 28` |
| Number format | from `rtl/utils/export/fixed_point.svh`: `SNN_DWIDTH 12`, `SNN_FRAC 4`, `SNN_WWIDTH 4` |
| Derived | `CLKS_PER_BIT = 434` (log: `Parameter \CLKS_PER_BIT = 434`), so the UART bit counter is 9 bits |

Yosys only does synthesis for MAX 10. There is no open-source place-and-route or
bitstream generation for this family, so timing and the final `.sof` come from
Quartus.

## Reproducing the results

The number format comes from the export, so export first, from the repository
root:

```bash
python model/export_rtl.py --index 7 --wwidth 4     # Q8.4 datapath, 4-bit weights
```

Then, from `rtl/` (logs are ignored by git):

| Script | What it reports | Run time (M1 Pro) |
|---|---|---|
| [`syn/read_design.ys`](read_design.ys) | Shared: reads and elaborates the design (used by the three below) | ~1 s |
| [`syn/fpga_top.ys`](fpga_top.ys) | Resources, flattened (the headline numbers) | ~35 s (was ~95 s at 32 bits) |
| [`syn/fpga_top_hier.ys`](fpga_top_hier.ys) | Resources per module (`-noflatten`) | ~25 s (was ~55 s) |
| [`syn/fpga_top_depth.ys`](fpga_top_depth.ys) | Longest logic path, whole design | ~30 s (was ~70 s) |

```bash
yosys -s syn/fpga_top.ys       -l syn/fpga_top.log
yosys -s syn/fpga_top_hier.ys  -l syn/fpga_top_hier.log
yosys -s syn/fpga_top_depth.ys -l syn/fpga_top_depth.log
grep -A30 "Longest topological path" syn/fpga_top_depth.log
```

The flattened run is deterministic (repeated runs give identical counts).

## Number format and accuracy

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

## What is synthesized

The full design, `fpga_top`: UART receiver and transmitter, `sys_top` (control
FSM, image buffer, spike counters, prediction) and `snn_top` (spike encoder,
sliding window, 3 conv channels with leaky neurons, linear layer with 10
accumulators and 10 output neurons).

| After elaboration (`script syn/read_design.ys; stat`) | Original | Now |
|---|---|---|
| Word-level cells | 674 | 729 (adds the sign-extension of the narrow weights) |
| Memories | 18 | 18 |
| Memory bits | 618,400 | 96,636 |

Parameterised modules become separate copies only when their parameters differ:

| Module | Instances | Copies after elaboration | Why |
|---|---|---|---|
| `conv` | 3 | 3 | each has its own `FILE_PATH` (filter weights) |
| `weight_mem` | 10 | 10 | each has its own `lin_w<i>.txt` |
| `neuron_mem` | 3 | 1 | identical parameters |
| `lky_neuron` | 13 | 1 | identical parameters |
| `accumulator` | 10 | 1 | identical parameters |

## Resources

### Totals (flattened, `syn/fpga_top.ys`)

```
5025 cells
  27   $__M9K_ALTSYNCRAM_SINGLEPORT_FULL
   2   $not
1416   dffeas
3580   fiftyfivenm_lcell_comb
```

The `$not` cells are inverters on output ports (for example
`assign ready = !busy` in `uart_tx`); Quartus absorbs them into LUTs.

### Block RAM: what became an M9K

From the `MEMORY_BRAM` section of the log. Rule 1.4 is the 1K×8 shape of
`+/intel/common/brams_m9k.txt`; rule 1.8 is 256×32.

| Memory | Now: size → shape → M9K | Original: size → shape → M9K | Change |
|---|---|---|---|
| `weight_mem` ×10 (linear weights, 3 channels) | 577 × 12 → 1K×8 (2 wide × 1 deep) → **2 each, 20** | 577 × 96 → 256×32 (3 × 3) → 9 each, 90 | −70 |
| `neuron_mem` ×3 (conv neuron voltages) | 577 × 12 → 1K×8 (2 × 1) → **2 each, 6** | 577 × 32 → 256×32 (1 × 3) → 3 each, 9 | −3 |
| `pixel_mem` (image buffer) | 784 × 8 → 1K×8 → **1** | same → 1 | 0 |
| `conv.filter_stored` ×3, `snn_top.lin_bias_w` | not RAMs: `No acceptable bram resources found` | same | 0 |
| **Total** | **27** | **100** | **−73** |

- **The memories now need only one row of M9K.** With 12-bit words, the 1K×8
  shape is 1,024 deep, so 577 entries fit without stacking. At 32 bits, each
  memory needed 3 rows (256 deep each) and a 3-to-1 multiplexer on every output
  bit. That multiplexer cost 197 LUTs per `weight_mem` and 72 per `neuron_mem`,
  and it is now gone (0 LUTs each).
- The filter weights and the linear bias are never written and are read at
  constant indices, so they become constants in the logic and use no storage.
  Each conv "multiply" (`spike ? weight : 0`) is just wiring.

### Per module (`syn/fpga_top_hier.ys`)

| Module | Copies | LUTs now | LUTs before (32-bit) | Change | Registers now | Registers before | M9K now (before) |
|---|---|---|---|---|---|---|---|
| `accumulator` | 10 | **1,680** (168 each) | 5,390 (539 each) | −69% | 120 | 320 | |
| `conv` | 3 | **738** (211 / 297 / 230) | 2,591 | −72% | 802 | 1,766 | |
| `lky_neuron` | 13 | **676** (52 each) | 2,080 (160 each) | −68% | 0 | 0 | |
| `weight_mem` | 10 | **0** | 1,970 (197 each) | −100% | 0 | 20 | 20 (90) |
| `sliding_window` | 1 | 542 | 539 | ±0 | 160 | 160 | |
| `sys_top` (own logic) | 1 | 409 | 407 | ±0 | 145 | 145 | |
| `snn_top` (own logic) | 1 | 389 | 909 | −57% | 196 | 456 | |
| `neuron_mem` | 3 | **0** | 216 (72 each) | −100% | 0 | 6 | 6 (9) |
| `fpga_top` (own logic) | 1 | 184 | 185 | ±0 | 100 | 100 | |
| `uart_rx` | 1 | 83 | 83 | 0 | 35 | 35 | |
| `uart_tx` | 1 | 63 | 63 | 0 | 24 | 24 | |
| `spike_encoder` | 1 | 11 | 11 | 0 | 16 | 16 | |
| `pixel_mem` | 1 | 0 | 0 | 0 | 0 | 0 | 1 (1) |
| **Total (not flattened)** | | **4,775** | **14,444** | **−67%** | **1,598** | **3,048** | **27 (100)** |

The "before" column is step 2 of the history (32-bit, after the argmax fix). The
non-flattened total is higher than the flattened build because module
boundaries stop Yosys optimising across them; use it for the breakdown.

- **The datapath modules shrank by about two thirds**: accumulators, conv and
  neurons are all 12-bit arithmetic instead of 32-bit.
- **The control logic didn't change** (`sliding_window`, `sys_top`, `fpga_top`,
  UARTs). It doesn't depend on the data width, so it is now about a third of
  the design (about 1,300 of 4,775 LUTs).
- **The accumulators are still the largest block.** Each has four 12-bit
  adders: `alumacc` merges the 3-input `contrib` sum into one `$macc`
  (carry-save), but `bias + contrib` and `sum + contrib` remain two separate
  `$alu` cells.
- Yosys's MAX 10 flow builds adders from LUTs only and doesn't use the MAX 10
  carry chain. Quartus will, so its counts for arithmetic should be lower still.

## Logic depth (critical path)

### Whole design (`syn/fpga_top_depth.ys`)

```
Longest topological path in fpga_top (length=10):
    0: \sys.snn.gen_accum[1].accum1.sum [0]
    1 .. 6: (6 LUTs)
    7: \sys.snn.gen_accum[1].lky_f.v_new [7]
    8 .. 9: (2 LUTs)
   10: \sys.snn.gen_accum[1].lky_f.spk
   ff: \sys.snn.spk_out_lky_f [1]
```

At the end of each time step (`ts_done`), an output neuron takes the
accumulator's sum, computes its new voltage (`(v >>> 1) + I - reset`) and
compares it with the threshold, all in one cycle, into the spike register.
That's 7 levels for the voltage and 3 for the compare.

| History | Longest path | Where |
|---|---|---|
| Step 1 (32-bit) | 47 | `sys_top` argmax: `spk_count → prediction → led_pred` (9 comparators in series) |
| Step 2 (32-bit) | 26 | `conv_2` last adder stage: `res_four[0] + res_four[1] → result`, one 32-bit ripple add |
| **Now (12-bit, 4-bit weights)** | **10** | output neuron: `accum1.sum → lky_f → spk_out_lky_f` |

### Per module (generic `synth -lut 4`, same 4-input LUT mapping)

| Module | Longest path now | From → to (now) | Longest path at 32 bits | LUTs now (32-bit) | Registers now (32-bit) |
|---|---|---|---|---|---|
| `accumulator` (DWIDTH 12) | **12** | `spk_data_in[1]` → `sum[10]` | 25 | 146 (433) | 12 (32) |
| `lky_neuron` (DWIDTH 12, THRESH 16) | **9** | `volt_in[9]` → output | 20 | 54 (149) | 0 (0) |
| `conv` (DWIDTH 12, WWIDTH 4, channel 0) | **8** | `res_two[0][0]` → `res_three[0][10]` | 21 | 205 (598) | 210 (419) |
| `uart_tx` | 3 | `cnt[9]` → `frame[2]` | 3 | 40 (40) | 25 (25) |

Commands (from `rtl/`):

```bash
yosys -p "read_verilog -defer -sv design/accumulator.sv; chparam -set DWIDTH 12 accumulator; synth -top accumulator -lut 4; ltp -noff; stat"
yosys -p "read_verilog -defer -sv design/lky_neuron.sv; chparam -set DWIDTH 12 -set THRESH 16 lky_neuron; synth -top lky_neuron -lut 4; ltp -noff; stat"
yosys -p 'read_verilog -defer -sv design/conv.sv; chparam -set DWIDTH 12 -set WWIDTH 4 -set FILE_PATH "utils/export/conv_w0.txt" conv; synth -top conv -lut 4; ltp -noff; stat'
yosys -p "read_verilog -sv design/uart_tx.sv; synth -top uart_tx -lut 4; ltp -noff; stat"
```

The carry path through an adder grows with its width, so going from 32 to
12 bits cut every arithmetic path by more than half. The whole-design path (10)
is now in line with the per-module paths, and no single path stands out.

`lky_neuron`'s path inside the conv layer runs from a `neuron_mem` M9K read,
through the neuron, back into an M9K write. M9K clock-to-output and setup times
are slow, so that path may be the real critical one after place-and-route even
though it has fewer LUT levels.

### The argmax fix (step 1 → 2)

The original prediction logic was a combinational loop where each comparison
depended on the previous winner:

```systemverilog
for (int i=1; i<10; i++)
    if (spk_count[i] > spk_count[prediction]) prediction = 4'(i);
```

That is 9 comparators and 9 multiplexers in series in one cycle (47 levels). It
was replaced by an `ARGMAX` state in `sys_top` that compares one neuron per
cycle for 10 cycles after the last time step. It costs 10 cycles per image (out
of about 39,000) and 16 registers. The tie rule is unchanged (lowest index wins,
all-zero counts give 0). `sys_top`'s own logic fell from 736 to 407 LUTs.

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

## Warnings in the resource run (all understood)

From `syn/fpga_top.log`: `Warnings: 184 unique messages, 297 total` (was
3,208 at 32 bits).

| Count | Warning | Meaning |
|---|---|---|
| 260 | `Wire ... is used but has no driver` (all on M9K read data: `weight_mem` / `neuron_mem` `rd_data`, `pix_mem.pixel_out`) | A side effect of workaround 5. Cell types starting with `$` are treated as Yosys internal cells, so the final `check` pass does not know the M9K boxes drive their outputs. The wires are still used, so the logic after each RAM is intact. Fewer than before because the words are narrower. |
| 36 | `Replacing memory \X with list of registers` (`res_one` … `res_four`, `filter_weights`, `weight_one/two/three`, `lin_bias`, `resp`, `spk_mem`, `volt_lky_f_mem`, …) | Unpacked arrays read at constant indices, several at once. They are meant to be registers or wires, not RAMs. |
| 1 | `Feature 'synth_intel' is experimental` | As stated. |

## Verification

The simulations were rerun after every RTL change (fixes 2, 4, 7 and 8, and
each number format). The current configuration (Q8.4, 4-bit weights):

| Test | Result |
|---|---|
| `make run` (`sys_top_tb`, MNIST image 7, 50 steps, golden model compared every step) | `RESULT: PASS, 0 error(s)`, `MNIST label 9, RTL predicted 9, golden model predicted 9` |
| `make run TOP=snn_top_tb` | `RESULT: PASS, 0 error(s)` |
| `make uart` (`fpga_top_tb`, 10 MNIST images over UART, RTL compared with golden model) | `RESULT: PASS, 0 error(s)`, `RTL correct on 9/10 (matches the label)` (image 8 is a 5 that the model itself predicts as 4) |

Other formats checked in the same way, all PASS on all three tests:

| Format | Notes |
|---|---|
| Q8.8 16-bit | golden outputs byte-identical to the 32-bit design |
| Q8.4 12-bit; 6-bit (lossless) weights | golden outputs byte-identical to Q8.4 with 12-bit weights |
| Q8.4 12-bit; Q8.3 11-bit | |
| Q6.4 10-bit | 188 wrapped values in the UART batch; the RTL still matched the golden model, which confirms that the golden model's overflow behaviour matches the hardware |
| Q8.2 10-bit; 3-bit weights | |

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
- **Accuracy is for this trained network.** The format was chosen for these
  weights: 8 integer bits keep the measured voltages from overflowing, and
  4-bit weights hold because most weights are small. A retrained network should
  be re-checked with `model/precision_sweep.py`.

## Next steps

1. **Quartus place-and-route** for the 10M50DAF484C7G. Write an `.sdc` file
   (`create_clock -period 20 [get_ports clk]` and constraints for the UART and
   reset inputs), and get Fmax and the post-fit critical path. Compare its LE,
   register and M9K counts with this report.
2. Possible further savings:
   - share the accumulator's adder: `(clear ? bias : sum) + contrib` instead of
     two adders (10 fewer 12-bit adders);
   - narrow the accumulator's `contrib` (the sum of three 4-bit weights) to
     `WWIDTH + 2` bits instead of `DWIDTH`;
   - 3-bit weights at Q8.2 would halve the weight M9Ks (20 → 10) for about 0.8%
     accuracy.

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
