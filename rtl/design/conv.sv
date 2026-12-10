

module conv #(
	DIMENSIONS = 5, 
	DWIDTH = 32, 
	WWIDTH = DWIDTH,     // stored weight bits, sign-extended to DWIDTH
	FILE_PATH = "weights.txt"
	)(
		input logic clk, 
		input logic reset, 

		input logic [24:0] data_i,   // 5x5 window, bit kh*5+kw (bit 0 = top-left)
		input logic [9:0] window_idx, 
		input logic window_valid,
		input logic first_i,     // window belongs to the first time step

		output logic [DWIDTH-1:0] result_o,
		output logic result_valid,
		output logic [9:0] window_idx_o,
		output logic first_o     // first_i, delayed to line up with result_o

	); 

// filter file: 25 weights (index kh*5+kw, same order as PyTorch weight[c,0,kh,kw])
// then the channel bias at index 25. WWIDTH-bit two's complement fixed point,
// sign-extended to the DWIDTH datapath.
logic [WWIDTH-1:0] filter_stored [0:25]; 

initial begin 
	$readmemh(FILE_PATH, filter_stored); 
end 

logic [DWIDTH-1:0] filter_weights [0:25]; 
for (genvar k = 0; k < 26; k++) begin : gen_sext
	assign filter_weights[k] = DWIDTH'($signed(filter_stored[k]));
end

logic [DWIDTH-1:0] res_one [0:12];
logic [9:0] window_idx_one; 
logic window_valid_one;
logic first_one; 

logic [DWIDTH-1:0] res_two [0:6]; 
logic [9:0] window_idx_two; 
logic window_valid_two; 
logic first_two; 

logic [DWIDTH-1:0] res_three [0:3]; 
logic [9:0] window_idx_three; 
logic window_valid_three; 
logic first_three; 

logic [DWIDTH-1:0] res_four [0:1]; 
logic [9:0] window_idx_four; 
logic window_valid_four; 
logic first_four; 

logic [DWIDTH-1:0] result; 
logic [9:0] window_idx_final; 
logic window_valid_final; 
logic first_final; 

assign result_o = result; 
assign window_idx_o = window_idx_final; 
assign result_valid = window_valid_final; 
assign first_o = first_final; 
// Res_one result 
always_ff @(posedge clk) begin 
	
	for (int i =0; i < 12; i++) begin 
		res_one[i] <= (data_i[i*2] ? filter_weights[i*2] : 0 ) + (data_i[(i*2)+1] ? filter_weights[(i*2)+1] : 0 ); 
	end
	res_one[12] <= (data_i[24] ? filter_weights[24] : 0) + filter_weights[25]; // + bias
	window_idx_one <= window_idx; 
	window_valid_one <= window_valid; 
	first_one <= first_i; 
end

// Res_two result 
always_ff @(posedge clk) begin 
	
	for (int i =0; i < 6; i++) begin 
		res_two[i] <= res_one[i*2] + res_one[(i*2)+1];  
	end
	res_two[6] <= res_one[12]; 
	window_idx_two <= window_idx_one; 
	window_valid_two <= window_valid_one; 
	first_two <= first_one; 
end

// Res_three result 
always_ff @(posedge clk) begin 
	
	for (int i =0; i < 3; i++) begin 
		res_three[i] <= res_two[i*2] + res_two[(i*2)+1];  
	end
	res_three[3] <= res_two[6]; 
	window_idx_three <= window_idx_two; 
	window_valid_three <= window_valid_two; 
	first_three <= first_two; 
end

// Res_three result 
always_ff @(posedge clk) begin 
	
	for (int i =0; i < 2; i++) begin 
		res_four[i] <= res_three[i*2] + res_three[(i*2)+1];  
	end
	window_idx_four <= window_idx_three; 
	window_valid_four <= window_valid_three; 
	first_four <= first_three; 
end

// Res_three result 
always_ff @(posedge clk) begin 
	
		result <= res_four[0] + res_four[1];  
		window_idx_final <= window_idx_four; 
		window_valid_final <= window_valid_four; 
		first_final <= first_four; 
end

endmodule : conv
