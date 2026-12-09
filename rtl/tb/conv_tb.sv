module conv_tb; 

logic clk; 
logic reset;

logic [24:0] data_i; 

logic [31:0] result_o;
logic window_idx; 
logic window_valid; 
logic window_idx;
logic result_valid; 
logic window_idx_o; 

conv #(
.FILE_PATH("utils/weights.txt")
	)
conv1 (.*);

always #1 clk = ~clk; 

initial begin 
	$display("Simulation Start");
	window_idx=0; 
	reset = 0; 
	clk = 0; 
	data_i=0; 
	#4 
	data_i=1; 
	#2
	data_i=0; 
	#100
	$finish; 
end

initial begin 
	$dumpfile("sim/conv.vcd"); 
	$dumpvars(0, conv_tb); 
end

endmodule 
