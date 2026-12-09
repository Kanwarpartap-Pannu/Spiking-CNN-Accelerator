// fpga_top testbench: plays the host PC on the other end of the UART.
//
// For each MNIST image in utils/export/mnist_images.txt (written by
// model/export_rtl.py, default test images 0..9) it:
//   1. prints the image as ASCII art
//   2. sends its 784 pixels over uart_rx, one 8N1 byte at a time
//   3. waits for the 11-byte reply on uart_tx (prediction + 10 spike counts)
//   4. prints the RTL prediction next to the label and the golden model, and
//      checks the reply against the golden model byte for byte
//
// The images go one after another with no reset, exactly as on the board.
// The baud rate is set high relative to the clock (16 clocks per bit) so the
// simulation is fast; the board uses CLK_FREQ / BAUD of fpga_top.

module fpga_top_tb;

// ---- test settings -----------------------------------------------------------
localparam int    CLK_FREQ     = 1_600_000;   // 16 clocks per bit in simulation
localparam int    BAUD         = 100_000;
localparam int    CPB          = CLK_FREQ / BAUD;
localparam int    NUM_PIX      = 28*28;
localparam int    MAX_IMAGES   = 100;
localparam int    EXP_PER_IMG  = 14;          // index, label, golden, float, 10 counts
localparam string EXPORT       = "utils/export/";

// ---- DUT ---------------------------------------------------------------------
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

// waveforms only with +wave (make uart WAVE=1). sim/lint.vlt leaves the SNN
// internals out of this testbench's trace; a full dump of a 10-image batch is ~2 GB.
initial begin
	if ($test$plusargs("wave")) begin
		$dumpfile("sim/fpga_top_tb.vcd");
		$dumpvars(0, fpga_top_tb);
	end
end

// ---- testbench state ------------------------------------------------------------
logic [7:0] images   [0:MAX_IMAGES*NUM_PIX-1];
logic [7:0] expected [0:MAX_IMAGES*EXP_PER_IMG-1];
logic [7:0] count_f  [0:0];
logic [7:0] reply    [0:10];
logic [7:0] img_num;                  // image being sent (visible in the waveform)
int n_images, n_correct, n_golden, errors;

// ---- UART host side -------------------------------------------------------------
task automatic uart_send(input logic [7:0] b);
	uart_rx = 1'b0;                               // start bit
	repeat (CPB) @(negedge clk);
	for (int i=0; i<8; i++) begin                 // data, LSB first
		uart_rx = b[i];
		repeat (CPB) @(negedge clk);
	end
	uart_rx = 1'b1;                               // stop bit
	repeat (CPB) @(negedge clk);
endtask

task automatic uart_recv(output logic [7:0] b, output bit ok);
	int waited = 0;
	ok = 1;
	while (uart_tx != 1'b0 && waited < 60*NUM_PIX*2 + 1000) begin   // wait for a start bit
		@(negedge clk);
		waited++;
	end
	if (uart_tx != 1'b0) begin
		ok = 0;
		return;
	end
	repeat (CPB/2) @(negedge clk);                // middle of the start bit
	if (uart_tx != 1'b0) ok = 0;
	for (int i=0; i<8; i++) begin
		repeat (CPB) @(negedge clk);
		b[i] = uart_tx;
	end
	repeat (CPB) @(negedge clk);                  // stop bit
	if (uart_tx != 1'b1) ok = 0;
endtask

// ---- ASCII art: 2 characters per pixel so the digit is not squashed ----------------
task automatic show_image(input int k);
	string ramp = " .:-=+*#%@";
	string row;
	int lvl;
	$display("  +%s+", {56{"-"}});
	for (int r=0; r<28; r++) begin
		row = "";
		for (int c=0; c<28; c++) begin
			lvl = int'(images[k*NUM_PIX + r*28 + c]) * 10 / 256;
			row = {row, ramp.substr(lvl, lvl), ramp.substr(lvl, lvl)};
		end
		$display("  |%s|", row);
	end
	$display("  +%s+", {56{"-"}});
endtask

// ---- main -------------------------------------------------------------------------
initial begin
	string counts;
	bit ok;
	int base, label, gold, flt;

	clk = 0;
	rst_n = 0;
	uart_rx = 1'b1;
	img_num = 0;
	n_correct = 0;
	n_golden = 0;
	errors = 0;

	$readmemh({EXPORT, "mnist_count.txt"}, count_f);
	$readmemh({EXPORT, "mnist_images.txt"}, images);
	$readmemh({EXPORT, "mnist_expected.txt"}, expected);
	n_images = int'(count_f[0]);
	if (n_images < 1 || n_images > MAX_IMAGES) begin
		$display("ERROR: %s has %0d images, expected 1..%0d (run model/export_rtl.py)", "mnist_count.txt", n_images, MAX_IMAGES);
		$finish;
	end

	repeat (5) @(negedge clk);
	rst_n = 1;
	repeat (5) @(negedge clk);

	for (int k=0; k<n_images; k++) begin
		img_num = 8'(k);
		base  = k*EXP_PER_IMG;
		label = int'(expected[base+1]);
		gold  = int'(expected[base+2]);
		flt   = int'(expected[base+3]);

		$display("");
		$display("==== image %0d of %0d: MNIST test image %0d, label %0d ====", k+1, n_images, expected[base], label);
		show_image(k);

		for (int p=0; p<NUM_PIX; p++) uart_send(images[k*NUM_PIX + p]);

		for (int i=0; i<11; i++) begin
			uart_recv(reply[i], ok);
			if (!ok) begin
				$display("ERROR: no valid reply byte %0d from the FPGA", i);
				errors++;
				$finish;
			end
		end

		counts = "";
		for (int i=0; i<10; i++) counts = {counts, $sformatf(" %0d", reply[i+1])};
		$display("  RTL prediction: %0d   %s", reply[0], (int'(reply[0]) == label) ? "(correct)" : $sformatf("(WRONG, label is %0d)", label));
		$display("  spike counts, neuron 0..9:%s", counts);
		$display("  golden model %0d | float snnTorch model %0d", gold, flt);

		if (int'(reply[0]) == label) n_correct++;
		if (int'(reply[0]) == gold) n_golden++;
		else begin
			$display("ERROR: RTL prediction %0d, golden model %0d", reply[0], gold);
			errors++;
		end
		for (int i=0; i<10; i++) begin
			if (reply[i+1] != expected[base+4+i]) begin
				$display("ERROR: neuron %0d: RTL %0d spikes, golden model %0d", i, reply[i+1], expected[base+4+i]);
				errors++;
			end
		end
		if (led_pred != reply[0][3:0]) begin
			$display("ERROR: led_pred = %0d, reply says %0d", led_pred, reply[0]);
			errors++;
		end
	end

	$display("");
	$display("==== RESULT: %s, %0d error(s) ====", (errors == 0) ? "PASS" : "FAIL", errors);
	$display("  %0d images sent over UART one by one, no reset in between", n_images);
	$display("  RTL correct on %0d/%0d (matches the label)", n_correct, n_images);
	$display("  RTL = golden model on %0d/%0d (prediction and all spike counts checked)", n_golden, n_images);
	$display("");
	$finish;
end

endmodule
