module neuron_mem #(
	parameter int DWIDTH = 32, 
	parameter int NEURON_COUNT = 100, 
	parameter int AWIDTH = $clog2(NEURON_COUNT), 
	parameter FILE_PATH = ""        // optional initial contents ("" = none)
	)(
	input logic clk,  
	input logic reset, 

	input logic [AWIDTH-1:0] rd_addr,
	input logic [AWIDTH-1:0] wr_addr,
	input logic wr_en, 
	input logic rd_en,
	input logic [(DWIDTH)-1:0] wr_data, 

	output logic [(DWIDTH)-1:0] rd_data 
	); 

	logic [(DWIDTH)-1:0] neuron_volt_mem [0:NEURON_COUNT]; 
	initial begin 
		if (FILE_PATH != "") $readmemh(FILE_PATH, neuron_volt_mem); 
	end

	always_ff @(posedge clk) begin 
		if (wr_en) begin 
			neuron_volt_mem[wr_addr] <= wr_data; 
		end

		if (rd_en) begin 
			rd_data <= neuron_volt_mem[rd_addr]; 
		end
			
	end
	


endmodule : neuron_mem
