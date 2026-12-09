// Image buffer, modelled as a single-port block RAM: synchronous write and
// synchronous (registered) read on one address port.
//
// pixel_out is the pixel at the address presented on the PREVIOUS clock edge
// (1 cycle read latency). On a write, pixel_out returns the old contents of
// that address (read-first), like the RAM templates in Vivado / Quartus.
module pixel_mem #(
	parameter int AWIDTH = 32,
	parameter int DIMENSIONS = 24
	)(
	input logic clk,
	input logic reset,

	input logic [7:0] pixel_in,
	input logic insert_en,
	input logic [AWIDTH-1:0] addr,

	output logic [7:0] pixel_out
	);

	logic [7:0] pixel_array [(DIMENSIONS*DIMENSIONS)-1:0];

	always_ff @(posedge clk) begin
		if (insert_en) begin
			pixel_array[addr] <= pixel_in;
		end
		pixel_out <= pixel_array[addr];
	end

	endmodule : pixel_mem
