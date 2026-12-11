// sys_top testbench: drives the system the way a host would.
//
//   pass 1: load the MNIST image exported by model/export_rtl.py, run NUM_STEPS_1
//           time steps, and compare every time step's output spikes and the final
//           spike counts with the Python golden model (utils/export/expected_*.txt)
//   pass 2: load a built-in test image, run NUM_STEPS_2 time steps
//           (no reset in between: checks the design is ready for the next image)
//
// Regenerate the exported files with:  python model/export_rtl.py [--index N]
//
// Checks:
//   - pixel_mem holds the image after each load
//   - window_idx runs 0 .. NUM_WIN-1 in every time step
//   - first_step reaches the neurons with the right windows: step 1 reads a
//     voltage of 0, later steps read the stored voltage
//   - sys_top's spike counts and prediction match the testbench's own count of
//     snn_top's output spikes, and the right number of time steps came back

`include "fixed_point.svh"   // SNN_NUM_STEPS

module sys_top_tb;

// ---- test settings -----------------------------------------------------------
localparam int    DIM         = 28;     // image is DIM x DIM pixels
localparam int    NUM_STEPS_1 = `SNN_NUM_STEPS;  // time steps for pass 1 (as exported)
localparam int    NUM_STEPS_2 = 10;     // time steps for pass 2
localparam int    NUM_PIX     = DIM*DIM;
localparam int    NUM_WIN     = (DIM-4)*(DIM-4);
localparam string EXPORT      = "utils/export/";
localparam string IMG_FILE    = {EXPORT, "image.txt"};   // pass 1 image (empty = built-in bar, no golden check)
localparam bit    GOLDEN      = (NUM_STEPS_1 == `SNN_NUM_STEPS);  // compare pass 1 with the golden model
                                        // (set 0 if IMG_FILE is not the exported image)

// ---- DUT ---------------------------------------------------------------------
logic clk;
logic rst;
logic [7:0] pixel_in;
logic send_valid;
logic start;
logic [7:0] num_steps;
logic busy;
logic done;
logic [3:0] prediction;
logic [9:0][7:0] spk_count;

sys_top #(
	.DIMENSIONS(DIM)
	) sys (
	.* );

always #1 clk = ~clk;

initial begin
	$dumpfile("sim/sys_top_tb.vcd");
	$dumpvars(0, sys_top_tb);
end

// ---- testbench state (all visible in the waveform) -----------------------------
logic [7:0] image [0:NUM_PIX-1];
logic [7:0] pass_num;             // which forward pass is running
logic [7:0] ref_steps;            // output pulses seen this pass (testbench's own count)
logic [7:0] ref_count [0:9];      // spikes per neuron this pass (testbench's own count)
logic [7:0] lky_step;             // time step of the window now at the conv neurons
logic [9:0] exp_win_idx;          // window index the sliding window should be on
int         errors;
int         stale_ignored;        // step-1 reads where memory held a non-zero voltage
logic [9:0] exp_spikes [0:NUM_STEPS_1-1];  // golden output spikes per time step
logic [7:0] exp_counts [0:9];             // golden spike counts
logic [3:0] exp_label  [0:2];             // label, golden prediction, float prediction
int         spike_mismatch;       // time steps where the RTL spikes differ from golden
int         pass1_pred;           // pass 1 prediction, repeated in the final summary

// ---- tasks --------------------------------------------------------------------
task automatic make_image(input int kind);
	for (int r=0; r<DIM; r++) begin
		for (int c=0; c<DIM; c++) begin
			if (kind == 0) image[r*DIM + c] = (r >= 3 && r < DIM-3 && c >= DIM/2-2 && c < DIM/2+2) ? 8'd255 : 8'd0;  // vertical bar
			else           image[r*DIM + c] = (c >= 3 && c < DIM-3 && r >= DIM/2-2 && r < DIM/2+2) ? 8'd255 : 8'd0;  // horizontal bar
		end
	end
endtask

task automatic load_image();
	for (int p=0; p<NUM_PIX; p++) begin
		pixel_in = image[p];
		send_valid = 1;
		@(negedge clk);
	end
	send_valid = 0;
	pixel_in = 0;
	for (int p=0; p<NUM_PIX; p++) begin
		if (sys.pix_mem.pixel_array[p] != image[p]) begin
			$display("ERROR: pixel_mem[%0d] = %0d, expected %0d", p, sys.pix_mem.pixel_array[p], image[p]);
			errors++;
		end
	end
endtask

task automatic run_pass(input int steps, input string what);
	int best;
	string counts;
	time t_start;
	pass_num = pass_num + 1;
	num_steps = 8'(steps);
	$display("");
	$display("==== pass %0d: %s, %0d time steps ====", pass_num, what, steps);
	start = 1;
	@(negedge clk);
	start = 0;

	t_start = $time;
	fork
		begin
			@(posedge done);
			$display("  latency: %0d clock cycles (%0d per time step)",
			         ($time - t_start) / 2, ($time - t_start) / 2 / steps);  // clock period is 2 time units
		end
		begin
			repeat (steps*NUM_PIX + 1000) @(posedge clk);
			$display("ERROR: pass %0d timed out", pass_num);
			errors++;
		end
	join_any
	disable fork;
	@(negedge clk);

	if (ref_steps != 8'(steps)) begin
		$display("ERROR: %0d time steps came back, expected %0d", ref_steps, steps);
		errors++;
	end
	best = 0;
	counts = "";
	for (int i=0; i<10; i++) begin
		counts = {counts, $sformatf(" %0d", spk_count[i])};
		if (spk_count[i] != ref_count[i]) begin
			$display("ERROR: neuron %0d count %0d, testbench counted %0d", i, spk_count[i], ref_count[i]);
			errors++;
		end
		if (ref_count[i] > ref_count[best]) best = i;
	end
	$display("  spike counts, neuron 0..9:%s  ->  prediction %0d", counts, prediction);
	if (prediction != 4'(best)) begin
		$display("ERROR: prediction %0d, expected %0d", prediction, best);
		errors++;
	end
	if (busy) begin
		$display("ERROR: still busy after done");
		errors++;
	end
endtask

// ---- stimulus -------------------------------------------------------------------
initial begin
	clk = 0;
	rst = 0;
	pixel_in = 0;
	send_valid = 0;
	start = 0;
	num_steps = 0;
	pass_num = 0;
	errors = 0;
	stale_ignored = 0;
	spike_mismatch = 0;
	if (GOLDEN) begin
		$readmemb({EXPORT, "expected_spikes.txt"}, exp_spikes);
		$readmemh({EXPORT, "expected_counts.txt"}, exp_counts);
		$readmemh({EXPORT, "expected_label.txt"}, exp_label);
	end

	repeat (3) @(negedge clk);
	rst = 1;
	@(negedge clk);

	// pass 1
	if (IMG_FILE != "") $readmemh(IMG_FILE, image);
	else make_image(0);
	load_image();
	run_pass(NUM_STEPS_1, GOLDEN ? {"MNIST image ", IMG_FILE} : "pass 1 image");
	pass1_pred = int'(prediction);
	if (GOLDEN) begin
		for (int i=0; i<10; i++) begin
			if (spk_count[i] != exp_counts[i]) begin
				$display("ERROR: neuron %0d: RTL %0d spikes, golden model %0d", i, spk_count[i], exp_counts[i]);
				errors++;
			end
		end
		$display("  label %0d | golden model %0d | float snnTorch model %0d", exp_label[0], exp_label[1], exp_label[2]);
		$display("  golden model match: %0d of %0d time steps, spike for spike", NUM_STEPS_1 - spike_mismatch, NUM_STEPS_1);
		if (prediction != exp_label[1]) begin
			$display("ERROR: RTL prediction differs from the golden model");
			errors++;
		end
	end

	// pass 2: new image, no reset
	repeat (5) @(negedge clk);
	make_image(1);
	load_image();
	run_pass(NUM_STEPS_2, "built-in horizontal bar (checks a second image runs without reset; no expected answer)");

	$display("");
	$display("==== RESULT: %s, %0d error(s) ====", (errors == 0) ? "PASS" : "FAIL", errors);
	if (GOLDEN) $display("  MNIST label %0d, RTL predicted %0d, golden model predicted %0d", exp_label[0], pass1_pred, exp_label[1]);
	$display("  step 1 of each pass ignored %0d non-zero leftover voltages (conv channel 0)", stale_ignored);
	$display("");
	$finish;
end

// ---- reference spike count (independent of sys_top's counters) -------------------
always @(posedge clk) begin
	if (!rst || start) begin
		ref_steps <= 0;
		for (int i=0; i<10; i++) ref_count[i] <= 0;
	end
	else if (sys.spk_out_valid_f) begin
		ref_steps <= ref_steps + 1;
		if (GOLDEN && pass_num == 1 && sys.spk_out_lky_f != exp_spikes[ref_steps]) begin
			$display("ERROR: time step %0d: RTL spikes %b, golden %b", ref_steps, sys.spk_out_lky_f, exp_spikes[ref_steps]);
			spike_mismatch++;
			errors++;
		end
		for (int i=0; i<10; i++) begin
			if (sys.spk_out_lky_f[i]) ref_count[i] <= ref_count[i] + 1;
		end
	end
end

// ---- check: window index runs 0 .. NUM_WIN-1 in every time step --------------------
always @(posedge clk) begin
	if (!rst) begin
		exp_win_idx <= 0;
	end
	else if (sys.snn.window_valid) begin
		if (sys.snn.window_idx != exp_win_idx) begin
			$display("ERROR: window_idx = %0d, expected %0d", sys.snn.window_idx, exp_win_idx);
			errors++;
		end
		exp_win_idx <= (exp_win_idx == 10'(NUM_WIN-1)) ? 0 : exp_win_idx + 1;
	end
end

// ---- check: first_step reaches the neurons with the right windows ------------------
always @(posedge clk) begin
	if (!rst || start) begin
		lky_step <= 0;
	end
	else begin
		if (sys.snn.valid_lky) begin
			if (sys.snn.first_lky != (lky_step == 0)) begin
				$display("ERROR: pass %0d step %0d window %0d has first_lky = %0b", pass_num, lky_step, sys.snn.ptr_lky, sys.snn.first_lky);
				errors++;
			end
			if (lky_step == 0) begin
				if (sys.snn.gen_lky[0].lky.volt_in != 0) begin
					$display("ERROR: pass %0d step 1 window %0d read volt %0h, expected 0", pass_num, sys.snn.ptr_lky, sys.snn.gen_lky[0].lky.volt_in);
					errors++;
				end
				if (sys.snn.rd_volt_ch0 != 0) stale_ignored++;
			end
			else if (sys.snn.gen_lky[0].lky.volt_in != sys.snn.rd_volt_ch0) begin
				$display("ERROR: pass %0d step %0d window %0d did not read its stored voltage", pass_num, lky_step, sys.snn.ptr_lky);
				errors++;
			end
			if (sys.snn.ptr_lky == 10'(NUM_WIN-1)) lky_step <= lky_step + 1;
		end
		if (sys.snn.ts_done && (sys.snn.first_ts != (ref_steps == 0))) begin
			$display("ERROR: pass %0d output neurons: first_ts = %0b at the end of step %0d", pass_num, sys.snn.first_ts, ref_steps);
			errors++;
		end
	end
end

endmodule
