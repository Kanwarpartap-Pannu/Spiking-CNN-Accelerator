// sys_top: control flow for one forward pass of the SNN.
//
//   1. IDLE  : load an image, one pixel per send_valid (row-major) into pixel_mem.
//   2. start : pulse with num_steps set. Spike counts clear, the run begins.
//   3. RUN   : stream the stored image into snn_top num_steps times, back to back.
//              first_step is high during the first pass, so every neuron in
//              snn_top starts from a voltage of 0 (no memory clear needed).
//   4. DRAIN : wait for the last time step's output spikes to come out.
//   5. ARGMAX: compare the 10 spike counts one per cycle (10 cycles) to find
//              the prediction. Sequential, so it is one compare deep instead
//              of a 9-compare chain in a single cycle.
//   6. done  : one-cycle pulse. spk_count and prediction stay valid until the
//              next start. snn_top's pointers have all wrapped back to 0, so
//              the next image can be loaded and run without a reset.
//
// Every snn_top output pulse (spk_out_valid_f, once per time step) adds that
// step's spikes to spk_count. prediction = neuron with the most spikes
// (lowest index wins a tie), registered, valid from done until the next start.

module sys_top #(
	parameter int DIMENSIONS = 24,
	parameter int STEP_W = 8              // bits for the step and spike counters (up to 255 steps)
	)(
	input  logic clk,
	input  logic rst,                     // active low, same as snn_top

	// image load (while idle)
	input  logic [7:0] pixel_in,
	input  logic send_valid,

	// run control
	input  logic start,                   // pulse: run a forward pass on the loaded image
	input  logic [STEP_W-1:0] num_steps,  // time steps for this forward pass (0 = ignored)

	output logic busy,
	output logic done,                    // one-cycle pulse when the forward pass is finished
	output logic [3:0] prediction,
	output logic [9:0][STEP_W-1:0] spk_count   // packed: spk_count[i] = neuron i (Yosys rejects unpacked-array ports)
	);

	localparam int NUM_PIX = DIMENSIONS*DIMENSIONS;
	localparam int PIX_W = $clog2(NUM_PIX);
	localparam logic [PIX_W-1:0] LAST_PIX = PIX_W'(NUM_PIX-1);

	typedef enum logic [1:0] {IDLE, RUN, DRAIN, ARGMAX} state_t;
	state_t state;

	logic [PIX_W-1:0] load_addr;   // next pixel_mem address to load
	logic [PIX_W-1:0] pix_cnt;     // pixel being streamed in the current time step
	logic [STEP_W-1:0] steps;      // num_steps, latched at start
	logic [STEP_W-1:0] step_cnt;   // time step being streamed in
	logic [STEP_W-1:0] out_cnt;    // time steps whose output spikes have come back
	logic [3:0] scan_idx;          // ARGMAX: neuron being compared this cycle
	logic [STEP_W-1:0] best_cnt;   // ARGMAX: highest spike count seen so far

	assign busy = (state != IDLE);

	// ---- pixel memory: written while idle, read while running -----------------------
	logic insert_en;
	logic [31:0] addr;
	logic [7:0] pixel_out;
	assign insert_en = (state == IDLE) && send_valid;
	assign addr = (state == IDLE) ? 32'(load_addr) : 32'(pix_cnt);

	pixel_mem #(
		.AWIDTH(32),
		.DIMENSIONS(DIMENSIONS)
		) pix_mem (
		.clk(clk),
		.reset(rst),
		.pixel_in(pixel_in),
		.insert_en(insert_en),
		.addr(addr),
		.pixel_out(pixel_out)
		);

	// ---- SNN ---------------------------------------------------------------------------
	logic snn_pixel_valid;
	logic first_step;
	logic [9:0] spk_out_lky_f;
	logic spk_out_valid_f;

	// pixel_mem's read is registered: the pixel for address pix_cnt comes out
	// one cycle later, so the valid and first-step flags are delayed to match
	always_ff @(posedge clk) begin
		if (!rst) begin
			snn_pixel_valid <= 1'b0;
			first_step <= 1'b0;
		end
		else begin
			snn_pixel_valid <= (state == RUN);
			first_step <= (state == RUN) && (step_cnt == 0);
		end
	end

	snn_top #(
		.DIMENSIONS(DIMENSIONS)
		) snn (
		.clk(clk),
		.reset(rst),
		.first_step(first_step),
		.pixel_in(pixel_out),
		.pixel_valid(snn_pixel_valid),
		.spk_out_lky_f(spk_out_lky_f),
		.spk_out_valid_f(spk_out_valid_f)
		);

	// ---- control FSM -------------------------------------------------------------------
	always_ff @(posedge clk) begin
		if (!rst) begin
			state <= IDLE;
			load_addr <= '0;
			pix_cnt <= '0;
			steps <= '0;
			step_cnt <= '0;
			done <= 0;
			scan_idx <= '0;
			best_cnt <= '0;
			prediction <= '0;
		end
		else begin
			done <= 0;
			case (state)
				IDLE: begin
					if (send_valid) begin
						load_addr <= (load_addr == LAST_PIX) ? '0 : load_addr + 1;
					end
					if (start && num_steps != 0) begin
						steps <= num_steps;
						pix_cnt <= '0;
						step_cnt <= '0;
						load_addr <= '0;   // the next image loads from pixel 0 again
						state <= RUN;
					end
				end

				RUN: begin
					if (pix_cnt == LAST_PIX) begin
						pix_cnt <= '0;
						if (step_cnt == steps - 1) state <= DRAIN;
						else step_cnt <= step_cnt + 1;
					end
					else begin
						pix_cnt <= pix_cnt + 1;
					end
				end

				DRAIN: begin
					// the last step's spikes are added to spk_count on this edge,
					// so the scan starts next cycle on the final counts
					if (spk_out_valid_f && out_cnt == steps - 1) begin
						state <= ARGMAX;
						scan_idx <= '0;
						best_cnt <= '0;
						prediction <= '0;
					end
				end

				// one neuron per cycle, 0..9 (10 cycles). Starting from best 0 /
				// index 0 with a strict > keeps the lowest index on a tie, and
				// gives 0 when every count is 0 (same rule as the old loop).
				// prediction is final on the same edge that raises done.
				ARGMAX: begin
					if (spk_count[scan_idx] > best_cnt) begin
						best_cnt <= spk_count[scan_idx];
						prediction <= scan_idx;
					end
					if (scan_idx == 4'd9) begin
						state <= IDLE;
						done <= 1;
					end
					else scan_idx <= scan_idx + 1;
				end

				default: state <= IDLE;
			endcase
		end
	end

	// ---- spike counting: once per time step ----------------------------------------------
	always_ff @(posedge clk) begin
		if (!rst || (state == IDLE && start)) begin
			out_cnt <= '0;
			for (int i=0; i<10; i++) spk_count[i] <= '0;
		end
		else if (spk_out_valid_f) begin
			out_cnt <= out_cnt + 1;
			for (int i=0; i<10; i++) begin
				if (spk_out_lky_f[i]) spk_count[i] <= spk_count[i] + 1;
			end
		end
	end

endmodule : sys_top
