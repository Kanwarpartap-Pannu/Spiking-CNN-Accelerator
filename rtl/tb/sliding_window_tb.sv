module sliding_window_tb; 

logic clk; 
logic reset;

logic  spk_in; 
logic  spk_valid; 

logic [24:0] window_o;
logic window_valid; 
logic [9:0] window_idx; 

sliding_window #(
	)
window1 (.*);

always #1 clk = ~clk; 

initial begin 
	$display("Simulation Start");
	clk = 0; 
	reset = 0; 
	spk_in=0;
	spk_valid=0; 
	#4 
	reset = 1; 
	spk_in=1;
	spk_valid=1; 
	#300
	spk_valid = 0; 
	$finish; 
end

initial begin 
	$dumpfile("sim/sliding_window.vcd"); 
	$dumpvars(0, sliding_window_tb); 
end

endmodule 
