# Spiking CNN Accelerator

A SystemVerilog accelerator for a small spiking convolutional neural network
(snnTorch) that classifies 28x28 MNIST digits. An image goes in over UART,
the FPGA runs a 50-time-step forward pass, and the prediction and the spike
count of each output neuron come back over UART.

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
            -> Conv2d(1, 3, 5)            -> Leaky (beta 0.5)   3 x 24 x 24
            -> Linear(3*24*24, 10)        -> Leaky (beta 0.5)   10 outputs
prediction = output neuron with the most spikes over 50 time steps
```

The hardware uses Q8.8 fixed point (threshold 256 = 1.0). beta = 0.5 is an
arithmetic shift, and neurons reset by subtraction, the same as `snn.Leaky`.

## Repository layout

| Path | What it holds |
| --- | --- |
| `model/spiking_net.py` | snnTorch model and training (from the original project) |
| `model/export_rtl.py` | Trains or loads the model, exports Q8.8 weights, and runs the bit-exact golden model |
| `rtl/design/` | RTL: spike encoder, sliding window, conv, leaky neuron, memories, accumulator, `snn_top`, `sys_top`, UART, `fpga_top` |
| `rtl/tb/` | Testbenches: unit tests, `snn_top_tb`, `sys_top_tb`, `fpga_top_tb`, UART co-simulation |
| `rtl/utils/export/` | Weight files and expected results written by `export_rtl.py` |
| `host/snn_host.py` | Host PC script: sends images over a serial port and checks the replies |

## Running it

You need Verilator and Python with `torch`, `torchvision` and `snntorch`.
GTKWave is optional, for waveforms.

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
