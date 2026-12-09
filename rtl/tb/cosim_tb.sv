// Co-simulation: fpga_top behind a virtual serial port, so a real host program
// (host/snn_host.py) can talk to the simulated FPGA exactly as it will talk to the board.
//
//   host script --bytes--> /dev/ttysNNN --DPI--> this testbench --bits--> uart_rx -> fpga_top
//   host script <--bytes-- /dev/ttysNNN <--DPI-- this testbench <--bits-- uart_tx <- fpga_top
//
// Run:  make cosim                  (then, in another terminal, the host script)
//       make cosim-test             (both at once, 10 images, compared with the golden model)
//
// Plusargs:
//   +max_images=N    stop after N replies (default: keep running)
//   +idle_s=S        stop after S seconds with no byte from the host (default 300)
//   +wave            write sim/cosim_tb.vcd

module cosim_tb;

import "DPI-C" function int  pty_open(input string port_file);
import "DPI-C" function int  pty_read_byte();
import "DPI-C" function void pty_write_byte(input int b);
import "DPI-C" function void pty_sleep_us(input int us);

// ---- settings -------------------------------------------------------------------
localparam int CLK_FREQ  = 1_600_000;   // 16 clocks per UART bit keeps the simulation fast
localparam int BAUD      = 100_000;     // (the host's baud setting does not matter for a pty)
localparam int CPB       = CLK_FREQ / BAUD;
localparam int POLL_CLKS = 200;         // clocks between polls while the host is quiet
localparam int POLL_US   = 50;          // and how long the CPU sleeps each time

// ---- DUT ------------------------------------------------------------------------
logic clk;
logic rst_n;
logic uart_rx;
logic uart_tx;
logic [3:0] led_pred;
logic led_busy;

fpga_top #(
	.CLK_FREQ(CLK_FREQ),
	.BAUD(BAUD)
	) dut (
	.* );

always #1 clk = ~clk;

initial begin
	if ($test$plusargs("wave")) begin
		$dumpfile("sim/cosim_tb.vcd");
		$dumpvars(0, cosim_tb);
	end
end

int max_images;
longint idle_polls_max;
int rx_bytes;      // bytes from the host
int tx_bytes;      // bytes back to the host
int replies;

initial begin
	int idle_s;
	clk = 0;
	rst_n = 0;
	uart_rx = 1'b1;
	rx_bytes = 0;
	tx_bytes = 0;
	replies = 0;
	if (!$value$plusargs("max_images=%d", max_images)) max_images = 0;
	if (!$value$plusargs("idle_s=%d", idle_s)) idle_s = 300;
	idle_polls_max = longint'(idle_s) * 1_000_000 / POLL_US;

	if (pty_open("sim/cosim_port.txt") != 0) begin
		$display("cosim: could not open a virtual serial port");
		$finish;
	end
	$display("cosim: simulated FPGA running (%0d clocks per UART bit), waiting for the host...", CPB);
	repeat (5) @(negedge clk);
	rst_n = 1;
end

// ---- host -> FPGA: take bytes from the port and drive them onto uart_rx, 8N1 ----------
task automatic uart_send(input logic [7:0] b);
	uart_rx = 1'b0;
	repeat (CPB) @(negedge clk);
	for (int i=0; i<8; i++) begin
		uart_rx = b[i];
		repeat (CPB) @(negedge clk);
	end
	uart_rx = 1'b1;
	repeat (CPB) @(negedge clk);
endtask

initial begin
	int b;
	longint idle = 0;
	wait (rst_n);
	forever begin
		b = pty_read_byte();
		if (b >= 0) begin
			idle = 0;
			uart_send(8'(b));
			rx_bytes++;
		end
		else begin
			idle++;
			if (idle > idle_polls_max) begin
				$display("cosim: no data from the host for a while, stopping (%0d bytes in, %0d replies out)", rx_bytes, replies);
				$finish;
			end
			pty_sleep_us(POLL_US);
			repeat (POLL_CLKS) @(negedge clk);
		end
	end
end

// ---- FPGA -> host: decode uart_tx and write each byte to the port ----------------------
initial begin
	logic [7:0] b;
	wait (rst_n);
	repeat (10) @(negedge clk);                 // let uart_tx settle high after reset
	forever begin
		wait (uart_tx == 1'b0);                 // start bit
		repeat (CPB/2) @(negedge clk);
		for (int i=0; i<8; i++) begin
			repeat (CPB) @(negedge clk);
			b[i] = uart_tx;
		end
		repeat (CPB) @(negedge clk);            // stop bit
		pty_write_byte(int'(b));
		tx_bytes++;
		if (tx_bytes % 11 == 0) begin
			replies++;
			$display("cosim: reply %0d sent, prediction %0d", replies, led_pred);
			if (max_images > 0 && replies >= max_images) begin
				repeat (100) @(negedge clk);
				$display("cosim: %0d images done, stopping", replies);
				$finish;
			end
		end
	end
end

endmodule
