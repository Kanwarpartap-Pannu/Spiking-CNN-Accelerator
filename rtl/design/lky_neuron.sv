// Leaky integrate-and-fire neuron, same update as snnTorch's snn.Leaky
// (reset_mechanism = "subtract"), in signed fixed point:
//
//   reset    = volt_in > THRESH             (did the neuron fire last step?)
//   volt_out = volt_in * beta + curr_in - reset * THRESH
//   spk      = volt_out > THRESH
//
// beta = 2^-BETA_SHIFT (BETA_SHIFT = 1 -> beta = 0.5), done as an arithmetic
// shift. Fixed point: THRESH = 2^FRAC is 1.0 (snn_top passes it), matching model/export_rtl.py.
module lky_neuron #(
	parameter int DWIDTH = 32,
	parameter int BETA_SHIFT = 1,
	parameter int THRESH = 256)(

	input logic clk,
	input logic reset,

	input logic [DWIDTH-1:0] curr_in,
	input logic [DWIDTH-1:0] volt_in,

	output logic spk,
	output logic [DWIDTH-1:0] volt_out);

	localparam logic signed [DWIDTH-1:0] TH = DWIDTH'(THRESH);

	logic signed [DWIDTH-1:0] v_in;
	logic signed [DWIDTH-1:0] i_in;
	logic signed [DWIDTH-1:0] v_reset;
	logic signed [DWIDTH-1:0] v_new;
	assign v_in = $signed(volt_in);
	assign i_in = $signed(curr_in);

	// keep every operand signed: a single unsigned operand makes the whole
	// expression unsigned and turns >>> into a logical shift
	assign v_reset = (v_in > TH) ? TH : '0;

	always_comb begin
		v_new = (v_in >>> BETA_SHIFT) + i_in - v_reset;
		spk = (v_new > TH);
		volt_out = v_new;
	end


endmodule : lky_neuron
