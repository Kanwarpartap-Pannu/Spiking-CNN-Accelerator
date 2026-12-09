module weight_mem #(
	parameter int BLOCK_SIZE = 10, 
	parameter int DWIDTH = 32, 
	parameter int NEURON_COUNT = 100, 
	parameter int AWIDTH = $clog2(NEURON_COUNT), 
	parameter FILE_PATH = "utils/weights.txt"
	)(
	input logic clk,  
	input logic reset, 

	input logic [AWIDTH-1:0] rd_addr,
	input logic rd_en,

	output logic [(DWIDTH)-1:0] rd_data 
	); 

	logic [(DWIDTH)-1:0] weight_mem [0:NEURON_COUNT]; 

	initial begin 
		$readmemh(FILE_PATH, weight_mem); 
	end

	always_ff @(posedge clk) begin 
		if (rd_en) begin 
			rd_data <= weight_mem[rd_addr]; 
		end
			
	end
	


endmodule : weight_mem
