# Spiking CNN Accelerator

A SystemVerilog accelerator for a small spiking convolutional neural network
(snnTorch) that classifies 28x28 MNIST digits. An image goes in over UART,
the FPGA runs a 2-time-step forward pass (1,589 clock cycles, about 32 µs at
50 MHz), and the prediction and the spike count of each output neuron come back
over UART. It scores 96.7% on the MNIST test set.

> **About this repository.** This is a fixed and finished version of a school
> project. The original design did not work end to end. I fixed it by
> rewriting the data flow by hand. I then used Claude (Anthropic's AI
> assistant, through Claude Code) to speed up verification and to finish the
> RTL around that core. The result is checked spike for spike against a
> bit-exact Python golden model. The [Credits](#credits) section says who
> did what.

## Network

```
28x28 image -> Poisson spike encoder (LFSR)
            -> Conv2d(1, 16, 5)           -> Leaky (beta 0.5)   16 x 24 x 24
            -> 2x2 max pool of the spikes (OR)                 16 x 12 x 12
            -> Linear(16*12*12, 10)       -> Leaky (beta 0.5)   10 outputs
prediction = output neuron with the most spikes over 2 time steps
```

The hardware uses Q8.4 fixed point for sums and voltages (12 bits, threshold
16 = 1.0) and stores every weight in 4 bits (same binary point, sign-extended).
beta = 0.5 is an arithmetic shift, and neurons reset by subtraction, the same as
`snn.Leaky`. The network is trained at 25 time steps and run at 2.

The pixels stream in one per clock, so a time step takes 784 cycles. All 16 conv
filters work in parallel on the same 5x5 window, and each pooled position is
added into the 10 Linear accumulators as it is produced.

| | Result |
| --- | --- |
| MNIST test accuracy (10,000 images, hardware arithmetic) | 96.72% |
| Latency per image | 1,589 cycles (31.8 µs at 50 MHz) |
| Intel MAX 10 10M50 (DE10-Lite), Yosys synthesis | 9,610 LUTs, 3,978 registers, 40 of 182 M9K |

How the network, number format and step count were chosen, and every synthesis
result along the way, are in [`rtl/syn/SYNTHESIS.md`](rtl/syn/SYNTHESIS.md).

## Repository layout

| Path | What it holds |
| --- | --- |
| `model/spiking_net.py` | The original project's snnTorch model and training notebook (3-channel network) |
| `model/export_rtl.py` | Trains or loads the hardware's network (`model/snn_weights.pt`), exports the weights, and runs the bit-exact golden model |
| `model/arch_sweep.py` | Trains candidate networks and scores them in float and in the hardware's fixed point |
| `model/hw_estimate.py` | First-order M9K, LUT and latency estimate for a candidate network |
| `model/precision_sweep.py` | Accuracy of the golden model across fixed-point formats |
| `rtl/design/` | RTL: spike encoder, sliding window, conv, leaky neuron, spike pool, memories, accumulator, `snn_top`, `sys_top`, UART, `fpga_top` |
| `rtl/syn/` | Yosys synthesis scripts for the MAX 10 and the synthesis report |
| `rtl/tb/` | Testbenches: unit tests, `snn_top_tb`, `sys_top_tb`, `fpga_top_tb`, UART co-simulation |
| `rtl/utils/export/` | Weight files, expected results and `fixed_point.svh` (format, channels, time steps) written by `export_rtl.py` |
| `host/snn_host.py` | Host PC script: sends images over a serial port and checks the replies |

## Running it

You need Verilator and Python with `torch`, `torchvision` and `snntorch`.
GTKWave is optional, for waveforms, and Yosys for synthesis.

```bash
python model/export_rtl.py
```

```bash
cd rtl && make run
```

| Command (in `rtl/`) | What it does |
| --- | --- |
| `make run` | `sys_top_tb`: whole system, compared with the golden model every time step |
| `make run TOP=snn_top_tb` | `snn_top` alone, one forward pass |
| `make uart` | `fpga_top_tb`: a batch of MNIST images over UART, checked byte for byte |
| `make cosim-test` | Simulated FPGA behind a virtual serial port, driven by `host/snn_host.py` |
| `make lint` | Verilator lint |
| `make run WAVE=1`, then `make wave` | Write a waveform, then open it in GTKWave |
| `yosys -s syn/fpga_top.ys -l syn/fpga_top.log` | Synthesis for the MAX 10 (see `rtl/syn/SYNTHESIS.md` for the others) |

On the board, use `fpga_top` (100 MHz clock, 115200 baud by default):

```bash
python host/snn_host.py --port /dev/tty.usbserial-XXXX
```

## Credits

### By hand (Kanwarpartap Pannu)

- The original school project: the snnTorch model and training
  (`model/spiking_net.py`) and the hardware architecture.
- The original RTL building blocks: spike encoder, sliding window, conv,
  leaky neuron, weight, neuron and pixel memories, and accumulator.
- The fix that made it work: rewriting the data flow through `snn_top`, from
  the encoder through the conv layer, the hidden neurons and the Linear
  accumulation to the output neurons.
- The early unit testbenches (`conv_tb`, `sliding_window_tb`), the Makefile
  setup and the GTKWave save files.

### With Claude (Claude Code, Anthropic)

Claude was used to speed up verification and to finish the RTL:

- **Verification:** `model/export_rtl.py`, which exports the weights and
  runs a bit-exact golden model (the same LFSR, integer sums and neuron
  update as the RTL). Also the self-checking testbenches `snn_top_tb`,
  `sys_top_tb` and `fpga_top_tb`, which compare every time step's output
  spikes and the final spike counts with that model.
- **Finishing the RTL:** the `sys_top` control flow (load, run, drain, done),
  the UART receiver and transmitter, and `fpga_top` with its serial protocol.
  Also bug fixes and comments across the existing modules.
- **System test:** the UART co-simulation (`cosim_tb.sv`, `cosim_pty.c`), the
  host script `host/snn_host.py`, and the `uart`, `cosim` and `cosim-test`
  Makefile targets.
- **Synthesis and optimisation**, directed by me step by step: the Yosys
  scripts and report, the sequential argmax, the narrower fixed-point format
  and 4-bit weights, the precision and architecture sweeps, and the move to the
  16-channel pooled network at 2 time steps (`spike_pool`, the generic
  `snn_top`, the pipelined accumulator).
