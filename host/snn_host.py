#!/usr/bin/env python
"""Host PC side of the SNN accelerator: send MNIST images over UART, one at a time,
and show the FPGA's prediction for each.

The same script talks to the board and to the Verilator co-simulation:

    python host/snn_host.py --port /dev/tty.usbserial-XXXX     # the FPGA board
    python host/snn_host.py --port auto                        # co-simulation (make cosim)

Protocol (fpga_top.sv), 8N1:
    host -> FPGA : 784 bytes, one 28x28 image, row-major, 0-255
    FPGA -> host : 11 bytes, prediction (0-9) then the spike count of neurons 0..9

Images:
    --source export   (default) the batch written by model/export_rtl.py
                      (rtl/utils/export/mnist_images.txt), with labels and the
                      golden-model answers, so every reply can be checked with --check
    --source mnist    MNIST test images --start .. --start+--count-1 (torchvision),
                      labels only

The golden answers assume the batch is the first thing the FPGA sees after
configuration or reset of the simulation, because the spike encoder's random
sequence carries on from image to image. On the board, re-program (or extend
fpga_top to reset the encoder) before a --check run.

Serial port: uses pyserial if installed (needed on Windows: pip install pyserial),
otherwise a small built-in termios driver (macOS / Linux).
"""

import argparse
import os
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
EXPORT_DIR = ROOT / "rtl" / "utils" / "export"
COSIM_PORT_FILE = ROOT / "rtl" / "sim" / "cosim_port.txt"

NUM_PIX = 28 * 28
REPLY_LEN = 11


# ---- serial port ---------------------------------------------------------------------
class PosixSerial:
    """Minimal raw 8N1 serial port with termios (macOS / Linux)."""

    def __init__(self, port, baud, timeout):
        import termios
        self.termios = termios
        self.timeout = timeout
        self.fd = os.open(port, os.O_RDWR | os.O_NOCTTY)
        attrs = termios.tcgetattr(self.fd)
        iflag, oflag, cflag, lflag, _, _, cc = attrs
        iflag &= ~(termios.IGNBRK | termios.BRKINT | termios.PARMRK | termios.ISTRIP |
                   termios.INLCR | termios.IGNCR | termios.ICRNL | termios.IXON | termios.IXOFF)
        oflag &= ~termios.OPOST
        lflag &= ~(termios.ECHO | termios.ECHONL | termios.ICANON | termios.ISIG | termios.IEXTEN)
        cflag &= ~(termios.CSIZE | termios.PARENB | termios.CSTOPB)
        cflag |= termios.CS8 | termios.CREAD | termios.CLOCAL
        speed = getattr(termios, f"B{baud}", None)
        if speed is None:
            raise ValueError(f"baud rate {baud} not supported by termios; install pyserial")
        cc[termios.VMIN] = 0
        cc[termios.VTIME] = 0
        termios.tcsetattr(self.fd, termios.TCSANOW, [iflag, oflag, cflag, lflag, speed, speed, cc])
        termios.tcflush(self.fd, termios.TCIOFLUSH)

    def write(self, data):
        view = memoryview(data)
        while view:
            n = os.write(self.fd, view)
            view = view[n:]

    def read(self, n):
        import select
        out = bytearray()
        deadline = time.monotonic() + self.timeout
        while len(out) < n:
            left = deadline - time.monotonic()
            if left <= 0:
                break
            ready, _, _ = select.select([self.fd], [], [], left)
            if ready:
                out += os.read(self.fd, n - len(out))
        return bytes(out)

    def close(self):
        os.close(self.fd)


def open_port(port, baud, timeout):
    try:
        import serial  # pyserial
        return serial.Serial(port, baud, timeout=timeout)
    except ImportError:
        return PosixSerial(port, baud, timeout)


def resolve_port(port, wait_s=60):
    if port != "auto":
        return port
    print(f"waiting for the co-simulation port ({COSIM_PORT_FILE.relative_to(ROOT)}) ...")
    deadline = time.monotonic() + wait_s
    while time.monotonic() < deadline:
        if COSIM_PORT_FILE.exists():
            name = COSIM_PORT_FILE.read_text().strip()
            if name and os.path.exists(name):
                return name
        time.sleep(0.2)
    sys.exit("no co-simulation running: start it with 'make cosim' in rtl/")


# ---- images ----------------------------------------------------------------------------
def read_hex(path):
    return [int(l, 16) for l in path.read_text().split("\n") if l.strip() and not l.startswith("//")]


def load_export():
    """(test index, image bytes, label, golden prediction, golden counts) per image."""
    count = read_hex(EXPORT_DIR / "mnist_count.txt")[0]
    pix = read_hex(EXPORT_DIR / "mnist_images.txt")
    exp = read_hex(EXPORT_DIR / "mnist_expected.txt")
    items = []
    for k in range(count):
        e = exp[14 * k: 14 * (k + 1)]
        items.append((e[0], bytes(pix[k * NUM_PIX:(k + 1) * NUM_PIX]), e[1], e[2], e[4:14]))
    return items


def load_mnist(start, count):
    from torchvision import datasets
    test = datasets.MNIST("/tmp/data/mnist", train=False, download=True)
    return [(i, bytes(test.data[i].numpy().astype("uint8").reshape(-1)), int(test.targets[i]), None, None)
            for i in range(start, start + count)]


def ascii_art(img):
    ramp = " .:-=+*#%@"
    lines = ["  +" + "-" * 56 + "+"]
    for r in range(28):
        lines.append("  |" + "".join(ramp[img[r * 28 + c] * 10 // 256] * 2 for c in range(28)) + "|")
    lines.append("  +" + "-" * 56 + "+")
    return "\n".join(lines)


# ---- main ------------------------------------------------------------------------------
def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--port", required=True, help="serial port, or 'auto' for the co-simulation")
    ap.add_argument("--baud", type=int, default=115200)
    ap.add_argument("--source", choices=["export", "mnist"], default="export")
    ap.add_argument("--start", type=int, default=0, help="first MNIST test image (--source mnist)")
    ap.add_argument("--count", type=int, default=None, help="number of images (default: the whole export batch, or 10)")
    ap.add_argument("--check", action="store_true", help="compare every reply with the golden model (--source export)")
    ap.add_argument("--timeout", type=float, default=60.0, help="seconds to wait for a reply")
    ap.add_argument("--quiet", action="store_true", help="do not print the images")
    args = ap.parse_args()

    if args.source == "export":
        items = load_export()
        if args.count is not None:
            items = items[:args.count]
    else:
        items = load_mnist(args.start, args.count or 10)

    port = resolve_port(args.port)
    ser = open_port(port, args.baud, args.timeout)
    print(f"connected to {port} at {args.baud} baud, sending {len(items)} image(s)")

    correct = golden_ok = errors = 0
    try:
        for k, (idx, img, label, gold, gold_counts) in enumerate(items):
            print(f"\n==== image {k + 1} of {len(items)}: MNIST test image {idx}, label {label} ====")
            if not args.quiet:
                print(ascii_art(img))

            t0 = time.monotonic()
            ser.write(img)
            reply = ser.read(REPLY_LEN)
            dt = time.monotonic() - t0
            if len(reply) != REPLY_LEN:
                print(f"ERROR: got {len(reply)} of {REPLY_LEN} reply bytes within {args.timeout:.0f} s")
                errors += 1
                break

            pred, counts = reply[0], list(reply[1:])
            verdict = "(correct)" if pred == label else f"(WRONG, label is {label})"
            print(f"  FPGA prediction: {pred}   {verdict}      [{dt:.2f} s round trip]")
            print(f"  spike counts, neuron 0..9: {' '.join(str(c) for c in counts)}")
            correct += int(pred == label)

            if gold is not None:
                match = pred == gold and counts == gold_counts
                golden_ok += int(match)
                print(f"  golden model: {gold}  {'(match)' if match else '(MISMATCH)'}")
                if args.check and not match:
                    print(f"ERROR: expected prediction {gold}, counts {gold_counts}")
                    errors += 1
    finally:
        ser.close()

    n = len(items)
    print(f"\n==== RESULT: {'PASS' if errors == 0 else 'FAIL'}, {errors} error(s) ====")
    print(f"  {n} images sent over {port}, one at a time")
    print(f"  FPGA correct on {correct}/{n} (matches the label)")
    if args.source == "export":
        print(f"  FPGA = golden model on {golden_ok}/{n} (prediction and all spike counts)")
    sys.exit(0 if errors == 0 else 1)


if __name__ == "__main__":
    main()
