// snn_top testbench: runs one full forward pass of NUM_STEPS time steps.
//
// It acts like sys_top will: reset once, stream the same image in NUM_STEPS
// times back to back (first_step high during step 1), and count each output
// neuron's spikes. The prediction is
// the neuron with the highest count. Everything it tracks (pix_idx, step_in,
// step_out, spk_count) is a plain signal, so it shows up in the waveform.

`include "fixed_point.svh"   // SNN_NUM_STEPS

module snn_top_tb;

// ---- test settings -----------------------------------------------------------
localparam int    DIM       = 28;       // image is DIM x DIM pixels (weight files are sized for 28)
localparam int    NUM_STEPS = `SNN_NUM_STEPS;  // time steps per forward pass (as exported)
localparam int    NUM_PIX   = DIM*DIM;
localparam int    NUM_WIN   = (DIM-4)*(DIM-4);
localparam string IMG_FILE  = "";       // optional hex file, one pixel per line, row-major
                                        // (empty = built-in vertical bar test image)

// ---- DUT ---------------------------------------------------------------------
logic clk;
logic reset;
logic first_step;

logic [7:0] pixel_in;
logic pixel_valid;

logic [9:0] spk_out_lky_f;
logic spk_out_valid_f;

snn_top # (
	.DIMENSIONS(DIM)
	) top_1 (
	.* );

always #1 clk = ~clk;

initial begin
	$dumpfile("sim/snn_top_tb.vcd");
	$dumpvars(0, snn_top_tb);
end

// ---- testbench state (all visible in the waveform) ----------------------------
logic [7:0] image [0:NUM_PIX-1];
logic [9:0] pix_idx;              // pixel being sent within the current time step
logic [7:0] step_in;              // time step currently being streamed in
logic [7:0] step_out;             // time steps whose output spikes have come back
logic [7:0] spk_count [0:9];      // spikes per output neuron so far
logic [9:0] exp_win_idx;          // window index the sliding window should be on
int         prediction;
int         errors;
int         stale_ignored;      // step-1 reads where memory held a non-zero voltage
logic [7:0] lky_step;           // time step of the window now at the conv neurons

// ---- stimulus: reset, then NUM_STEPS passes over the image ---------------------
initial begin
	clk = 0;
	reset = 0;
	first_step = 0;
	pixel_in = 0;
	pixel_valid = 0;
	pix_idx = 0;
	step_in = 0;

	if (IMG_FILE != "") begin
		$readmemh(IMG_FILE, image);
	end
	else begin
		for (int r=0; r<DIM; r++) begin
			for (int c=0; c<DIM; c++) begin
				image[r*DIM + c] = (r >= 3 && r < DIM-3 && c >= DIM/2-2 && c < DIM/2+2) ? 8'd255 : 8'd0;
			end
		end
	end

	repeat (3) @(negedge clk);
	reset = 1;

	for (int s=0; s<NUM_STEPS; s++) begin
		step_in = 8'(s);
		first_step = (s == 0);
		for (int p=0; p<NUM_PIX; p++) begin
			pix_idx = 10'(p);
			pixel_in = image[p];
			pixel_valid = 1;
			@(negedge clk);
		end
	end
	pixel_valid = 0;
	pixel_in = 0;
	first_step = 0;

	// wait for the last time step to drain out of the pipeline
	fork
		wait (step_out == 8'(NUM_STEPS));
		begin
			repeat (1000) @(posedge clk);
			$display("ERROR: timed out, only %0d of %0d time steps came back", step_out, NUM_STEPS);
			errors++;
		end
	join_any
	repeat (5) @(posedge clk);

	prediction = 0;
	for (int i=0; i<10; i++) begin
		if (spk_count[i] > spk_count[prediction]) prediction = i;
	end
	$display("");
	$display("==== snn_top forward pass: %0d time steps (built-in test image) ====", step_out);
	$display("  spike counts, neuron 0..9: %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d  ->  prediction %0d",
		spk_count[0], spk_count[1], spk_count[2], spk_count[3], spk_count[4],
		spk_count[5], spk_count[6], spk_count[7], spk_count[8], spk_count[9], prediction);
	$display("  step 1 ignored %0d non-zero leftover voltages (conv channel 0)", stale_ignored);
	$display("==== RESULT: %s, %0d error(s) ====", (errors == 0) ? "PASS" : "FAIL", errors);
	$display("");
	$finish;
end

// ---- monitor: count output spikes once per time step ----------------------------
always @(posedge clk) begin
	if (!reset) begin
		step_out <= 0;
		for (int i=0; i<10; i++) spk_count[i] <= 0;
	end
	else if (spk_out_valid_f) begin
		for (int i=0; i<10; i++) begin
			if (spk_out_lky_f[i]) spk_count[i] <= spk_count[i] + 1;
		end
		step_out <= step_out + 1;
	end
end

// ---- check: window index runs 0 .. NUM_WIN-1 in every time step ------------------
initial errors = 0;
always @(posedge clk) begin
	if (!reset) begin
		exp_win_idx <= 0;
	end
	else if (top_1.window_valid) begin
		if (top_1.window_idx != exp_win_idx) begin
			$display("ERROR: step %0d window_idx = %0d, expected %0d", step_in, top_1.window_idx, exp_win_idx);
			errors++;
		end
		exp_win_idx <= (exp_win_idx == 10'(NUM_WIN-1)) ? 0 : exp_win_idx + 1;
	end
end

// ---- check: first_step reaches the neurons with the right windows -----------------
// Step 1 windows must read 0 as the old voltage, later steps must read the memory.
initial stale_ignored = 0;
always @(posedge clk) begin
	if (!reset) begin
		lky_step <= 0;
	end
	else begin
		if (top_1.valid_lky) begin
			if (top_1.first_lky != (lky_step == 0)) begin
				$display("ERROR: window %0d of step %0d has first_lky = %0b", top_1.ptr_lky, lky_step, top_1.first_lky);
				errors++;
			end
			if (lky_step == 0) begin
				if (top_1.gen_lky[0].lky.volt_in != 0) begin
					$display("ERROR: step 1 window %0d read volt %0h, expected 0", top_1.ptr_lky, top_1.gen_lky[0].lky.volt_in);
					errors++;
				end
				if (top_1.rd_volt_ch0 != 0) stale_ignored++;
			end
			else if (top_1.gen_lky[0].lky.volt_in != top_1.rd_volt_ch0) begin
				$display("ERROR: step %0d window %0d did not read its stored voltage", lky_step, top_1.ptr_lky);
				errors++;
			end
			if (top_1.ptr_lky == 10'(NUM_WIN-1)) lky_step <= lky_step + 1;
		end
		if (top_1.ts_done && (top_1.first_ts != (step_out == 0))) begin
			$display("ERROR: output neurons: first_ts = %0b at the end of step %0d", top_1.first_ts, step_out);
			errors++;
		end
	end
end

endmodule
