// One Linear-layer output neuron's input sum for a time step:
//   sum = bias + sum over positions of (sum over channels of spike[c] ? weight[c] : 0)
// Each valid cycle adds one position: NUM_IN channel spikes and their weights,
// added into the sum one cycle later (see the pipeline below).
// Weights arrive WWIDTH bits each, packed {channel NUM_IN-1, ..., channel 0}, and
// are sign-extended to the DWIDTH datapath here.
module accumulator #(
	parameter int DWIDTH = 32,
	parameter int WWIDTH = DWIDTH,
	parameter int NUM_IN = 3
	)(
	input logic clk,
	input logic reset,

	input logic [NUM_IN-1:0] spk_data_in,
	input logic [NUM_IN*WWIDTH-1:0] weights,   // weight of channel c in bits [c*WWIDTH +: WWIDTH]
	input logic [DWIDTH-1:0] bias,             // Linear bias for this output neuron
	input logic valid,
	input logic clear,  // end of time step: start a new sum

	output logic [DWIDTH-1:0] sum_o
	);

	logic [DWIDTH-1:0] sum;
	assign sum_o = sum;

	// Two pipeline stages so the 16-input sum isn't one long path:
	//   stage 1: GROUP-input partial sums of the spike-gated weights, registered
	//   stage 2: the partial sums are added into the running sum
	// valid and clear go through stage 1 too, so the caller must raise clear
	// one cycle after the last valid input (snn_top does).
	localparam int GROUP = 4;
	localparam int NUM_G = (NUM_IN + GROUP - 1) / GROUP;

	logic [DWIDTH-1:0] part [NUM_G];
	logic [DWIDTH-1:0] part_q [NUM_G];
	logic valid_q;
	always_comb begin
		for (int g = 0; g < NUM_G; g++) begin
			part[g] = '0;
			for (int k = 0; k < GROUP; k++) begin
				if (g*GROUP + k < NUM_IN && spk_data_in[g*GROUP + k])
					part[g] = part[g] + DWIDTH'($signed(weights[(g*GROUP + k)*WWIDTH +: WWIDTH]));
			end
		end
	end

	logic [DWIDTH-1:0] contrib;
	always_comb begin
		contrib = '0;
		for (int g = 0; g < NUM_G; g++) contrib = contrib + part_q[g];
	end

	// every time step's sum starts from the bias (two's complement adds work
	// the same for signed and unsigned, so no signed types are needed here)
	always_ff @(posedge clk) begin
		if (!reset) begin
			sum <= bias;
			valid_q <= 0;
			for (int g = 0; g < NUM_G; g++) part_q[g] <= '0;
		end
		else begin
			valid_q <= valid;
			for (int g = 0; g < NUM_G; g++) part_q[g] <= part[g];
			if (clear) begin
				// a position arriving in the clear cycle belongs to the next time step
				sum <= bias + (valid_q ? contrib : '0);
			end
			else if (valid_q) begin
				sum <= sum + contrib;
			end
		end
	end


	endmodule : accumulator
