module accumulator #(
	parameter int DWIDTH = 32
	)(
	input logic clk,
	input logic reset,

	input logic [2:0] spk_data_in,
	input logic [DWIDTH-1:0] weight_one,   // channel 0 weight for this position
	input logic [DWIDTH-1:0] weight_two,   // channel 1
	input logic [DWIDTH-1:0] weight_three, // channel 2
	input logic [DWIDTH-1:0] bias,         // Linear bias for this output neuron
	input logic valid,
	input logic clear,  // end of time step: start a new sum

	output logic [DWIDTH-1:0] sum_o
	);

	logic [DWIDTH-1:0] sum;
	assign sum_o = sum;

	logic [DWIDTH-1:0] contrib;
	assign contrib = (spk_data_in[0] ? weight_one : '0) + (spk_data_in[1] ? weight_two : '0) + (spk_data_in[2] ? weight_three : '0);

	// every time step's sum starts from the bias (two's complement adds work
	// the same for signed and unsigned, so no signed types are needed here)
	always_ff @(posedge clk) begin
		if (!reset) begin
			sum <= bias;
		end
		else if (clear) begin
			// a window arriving in the clear cycle belongs to the next time step
			sum <= bias + (valid ? contrib : '0);
		end
		else if (valid) begin
			sum <= sum + contrib;
		end
	end


	endmodule : accumulator
