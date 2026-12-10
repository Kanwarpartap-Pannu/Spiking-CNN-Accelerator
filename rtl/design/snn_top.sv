// Number format (DWIDTH datapath bits, WWIDTH stored weight bits, FRAC fractional
// bits), written by model/export_rtl.py together with the weight files, so the
// RTL always matches them.
`include "fixed_point.svh"

module snn_top #(
	parameter int DIMENSIONS = 28, 
	// weight files written by model/export_rtl.py
	parameter FILTER_0 = "utils/export/conv_w0.txt",  // conv channel 0: 25 weights + bias
	parameter FILTER_1 = "utils/export/conv_w1.txt", 
	parameter FILTER_2 = "utils/export/conv_w2.txt", 
	parameter LIN_DIR  = "utils/export/",             // lin_w0.txt .. lin_w9.txt, lin_b.txt
	parameter int NUM_STEPS = 50, 
	parameter int AWIDTH = 32, 
	parameter int DWIDTH = `SNN_DWIDTH,   // datapath bits: every sum and membrane voltage
	parameter int WWIDTH = `SNN_WWIDTH,   // stored weight and bias bits (sign-extended to DWIDTH)
	parameter int FRAC   = `SNN_FRAC      // fractional bits of both: threshold 1.0 = 2^FRAC
	)(
	input logic clk, 
	input logic reset, 
	input logic first_step, // high while the pixels of time step 1 are streamed in;
	                        // every neuron then reads 0 as its old voltage

	input logic [7:0] pixel_in, 
	input logic pixel_valid, 
	
	output logic [9:0] spk_out_lky_f,
	output logic spk_out_valid_f 
	); 

// one time step = one pass over the image = (DIMENSIONS-4)^2 conv windows
localparam int NUM_WINDOWS = (DIMENSIONS-4)*(DIMENSIONS-4);
localparam int LAST_WINDOW = NUM_WINDOWS-1;
localparam int STRIDE = DIMENSIONS - 4; 
// address width of neuron_mem / weight_mem (one entry per window): 10 bits for 28x28
localparam int MEM_AW = $clog2(NUM_WINDOWS);


// STAGE ONE: CONV 


// ENCODER SETUP 
// IN: clk, pixel_value 
// OUT: spike 
logic spk_conv; 
logic [7:0] pixel_value;
assign pixel_value = pixel_in; 
spike_encoder # (
	) enc_1 (
		.spike(spk_conv), 
		.en(pixel_valid),   // one LFSR step per pixel sent
		.*
	); 

// SLIDING WINDOW setup 
// IN: clk, reset, spk_in, spk_valid
// OUT: window_o, window_valid, window_idx
logic spk_valid_conv; 
assign spk_valid_conv = pixel_valid; 
logic [24:0] window_o;  
logic window_valid; 
logic [$clog2((DIMENSIONS*DIMENSIONS)-1)-1:0] window_idx; 
sliding_window # (
	.DIMENSIONS(DIMENSIONS) 
	) window_1 (
		.spk_in(spk_conv), 
		.spk_valid(spk_valid_conv), 
		.*
		); 
	
// CONVULTION SETUP 
// IN: clk, reset, data_i, window_idx
// OUT: result_o, window_idx_o 
logic [DWIDTH-1:0] result_one_conv; 
logic result_one_valid_conv; 
logic [$clog2((DIMENSIONS*DIMENSIONS)-1)-1:0] ptr_one_conv; 
logic first_one_conv; // first-step flag, travels with each window
conv #(
	.DIMENSIONS(DIMENSIONS), 
	.DWIDTH(DWIDTH), 
	.WWIDTH(WWIDTH), 
	.FILE_PATH(FILTER_0)
	) conv_1 (
		.data_i(window_o), 
		.result_o(result_one_conv), 
		.result_valid(result_one_valid_conv), 
		.window_idx_o(ptr_one_conv), 
		.first_i(first_step), 
		.first_o(first_one_conv), 
		.*
		); 

// IN: clk, reset, data_i, window_idx
// OUT: result_o, window_idx_o 
logic [DWIDTH-1:0] result_two_conv; 
logic result_two_valid_conv; 
logic [$clog2((DIMENSIONS*DIMENSIONS)-1)-1:0] ptr_two_conv; 
conv #(
	.DIMENSIONS(DIMENSIONS), 
	.DWIDTH(DWIDTH), 
	.WWIDTH(WWIDTH), 
	.FILE_PATH(FILTER_1)
	) conv_2 (
		.data_i(window_o), 
		.result_o(result_two_conv), 
		.result_valid(result_two_valid_conv), 
		.window_idx_o(ptr_two_conv), 
		.first_i(first_step), 
		.first_o(), 
		.*
		); 

// IN: clk, reset, data_i, window_idx
// OUT: result_o, window_idx_o 
logic [DWIDTH-1:0] result_three_conv; 
logic result_three_valid_conv; 
logic [$clog2((DIMENSIONS*DIMENSIONS)-1)-1:0] ptr_three_conv; 
conv #(
	.DIMENSIONS(DIMENSIONS), 
	.DWIDTH(DWIDTH), 
	.WWIDTH(WWIDTH), 
	.FILE_PATH(FILTER_2)
	) conv_3 (
		.data_i(window_o), 
		.result_o(result_three_conv), 
		.result_valid(result_three_valid_conv), 
		.window_idx_o(ptr_three_conv), 
		.first_i(first_step), 
		.first_o(), 
		.*
		); 

logic [DWIDTH-1:0] result_conv [0:2];  
assign result_conv[0] = result_one_conv; 
assign result_conv[1] = result_two_conv; 
assign result_conv[2] = result_three_conv; 

// STAGE TWO: LKY_ONE 

// pipeline registers 
logic [DWIDTH-1:0] result_lky [0:2] ;  
logic result_one_valid_lky_one; 
logic [$clog2((DIMENSIONS*DIMENSIONS)-1)-1:0] ptr_one_lky_one; 
logic first_lky_one; 
always_ff @(posedge clk) begin 
	if (!reset) begin
		for (int i=0; i<3; i++) begin 
			result_lky[i] <= 0; 
		end
		result_one_valid_lky_one <= 0; 
		ptr_one_lky_one <= 0; 
		first_lky_one <= 0; 
	end
	else begin 
		for (int i=0; i<3; i++) begin 
			result_lky[i] <= result_conv[i]; 
		end
		result_one_valid_lky_one <= result_one_valid_conv; 
		ptr_one_lky_one <= ptr_one_conv; 
		first_lky_one <= first_one_conv; 
	end
end

// IN: clk, reset, curr_in, volt_in 
// OUT: spk, volt_out 
logic spk_lky_one; 
logic [DWIDTH-1:0] volt_out_lky_one; 
lky_neuron # (
	.DWIDTH(DWIDTH), 
	.THRESH(1 << FRAC)
	) lky_1 (
	.curr_in(result_lky[0]),
	.volt_in(first_lky_one ? '0 : rd_data_one), // step 1: ignore what is in memory
	.spk(spk_lky_one), 
	.volt_out(volt_out_lky_one),
	.*
	); 

// IN: clk, reset, curr_in, volt_in 
// OUT: spk, volt_out 
logic spk_lky_two; 
logic [DWIDTH-1:0] volt_out_lky_two; 
lky_neuron # (
	.DWIDTH(DWIDTH), 
	.THRESH(1 << FRAC)
	) lky_2 (
	.curr_in(result_lky[1]),
	.volt_in(first_lky_one ? '0 : rd_data_two), 
	.spk(spk_lky_two), 
	.volt_out(volt_out_lky_two),
	.*
	); 

// IN: clk, reset, curr_in, volt_in 
// OUT: spk, volt_out 
logic spk_lky_three; 
logic [DWIDTH-1:0] volt_out_lky_three; 
lky_neuron # (
	.DWIDTH(DWIDTH), 
	.THRESH(1 << FRAC)
	) lky_3 (
	.curr_in(result_lky[2]),
	.volt_in(first_lky_one ? '0 : rd_data_three), 
	.spk(spk_lky_three), 
	.volt_out(volt_out_lky_three),
	.*
	); 
//MEMORY setup - holds voltages for conv leaky neurons and the linear weights 
//IN: clk, reset addr, wr_en, read_en, block_in
//OUT: block_o, block_valid 
// sized to the memory's address port: .* connections must match its width exactly
logic [MEM_AW-1:0] rd_addr; 
// read ahead; after the last window wrap to 0 so window 0 of the next time step is ready
assign rd_addr = (!reset || ptr_one_lky_one == LAST_WINDOW) ? '0 : MEM_AW'(ptr_one_lky_one + 1'b1);
logic [MEM_AW-1:0] wr_addr; 
assign wr_addr = MEM_AW'(ptr_one_lky_one); 
logic wr_en; 
assign wr_en = result_one_valid_lky_one; 
logic rd_en; 
assign rd_en = (!reset) ? 1 : result_one_valid_lky_one; 

logic [(DWIDTH)-1:0] wr_data_one; 
assign wr_data_one = volt_out_lky_one; 
logic [(DWIDTH)-1:0] rd_data_one; 
neuron_mem # (
	.BLOCK_SIZE(6), 
	.DWIDTH(DWIDTH), 
	.NEURON_COUNT(NUM_WINDOWS), 
	.FILE_PATH("utils/weights.txt")   // ignored: first_step reads 0 in step 1
	) mem_1 (
	.wr_data(wr_data_one), 
	.rd_data(rd_data_one), 
	.* 	
		);

logic [(DWIDTH)-1:0] wr_data_two; 
assign wr_data_two = volt_out_lky_two; 
logic [(DWIDTH)-1:0] rd_data_two; 
neuron_mem # (
	.BLOCK_SIZE(6), 
	.DWIDTH(DWIDTH), 
	.NEURON_COUNT(NUM_WINDOWS), 
	.FILE_PATH("utils/weights.txt")   // ignored: first_step reads 0 in step 1
	) mem_2 (
	.wr_data(wr_data_two), 
	.rd_data(rd_data_two), 
	.* 	
		);

logic [(DWIDTH)-1:0] wr_data_three; 
assign wr_data_three = volt_out_lky_three; 
logic [(DWIDTH)-1:0] rd_data_three; 
neuron_mem # (
	.BLOCK_SIZE(6), 
	.DWIDTH(DWIDTH), 
	.NEURON_COUNT(NUM_WINDOWS), 
	.FILE_PATH("utils/weights.txt")   // ignored: first_step reads 0 in step 1
	) mem_3 (
	.wr_data(wr_data_three), 
	.rd_data(rd_data_three), 
	.* 	
		);

logic [2:0] spk_lky; 
assign spk_lky = {spk_lky_three, spk_lky_two, spk_lky_one};

// STAGE 3: LIN 
//
// Pipeline Registers 
logic [2:0] spk_lin; 
logic valid_lin; 
logic [9:0] ptr_lin;
logic first_lin; 
always_ff @(posedge clk) begin 
	if (!reset) begin 
		spk_lin<=0; 
		valid_lin<=0; 
		ptr_lin <= 0; 
		first_lin <= 0; 
	end
	else begin 
		spk_lin <= spk_lky; 
		valid_lin <= result_one_valid_lky_one; 
		ptr_lin <= ptr_one_lky_one; 
		first_lin <= first_lky_one; 
	end

end	

//accumulator
//IN: clk, reset, spk_data_in, weight_one, weight_two , weight_three, valid
//out: sum_o 
//
localparam int NUM_UNITS = 10;

// Shared signals
logic [2:0] spk_data_in;
assign spk_data_in = spk_lin;

logic [MEM_AW-1:0] rd_addr_w;
assign rd_addr_w = (!reset || ptr_lin == LAST_WINDOW) ? '0 : MEM_AW'(ptr_lin + 1'b1);

// end of time step: the last window is in the lin register this cycle,
// so one cycle later (ts_done) every accumulator holds the full sum
logic lin_last;
assign lin_last = valid_lin && (ptr_lin == LAST_WINDOW);
logic ts_done;
logic first_ts; // the time step that just finished was step 1
always_ff @(posedge clk) begin
	if (!reset) begin
		ts_done <= 0;
		first_ts <= 0;
	end
	else begin
		ts_done <= lin_last;
		first_ts <= first_lin;
	end
end

logic rd_en_w;
assign rd_en_w = (!reset) ? 1'b1 : valid_lin;

// Per-instance signals
// one weight_mem word per window position: {channel 2, channel 1, channel 0} weights,
// WWIDTH bits each, sign-extended to DWIDTH below
logic [(3*WWIDTH)-1:0] rd_data_w [NUM_UNITS];
logic [DWIDTH-1:0] weight_one [NUM_UNITS];
logic [DWIDTH-1:0] weight_two [NUM_UNITS];
logic [DWIDTH-1:0] weight_three [NUM_UNITS];
logic [DWIDTH-1:0] sum_o_lin [NUM_UNITS];
logic [NUM_UNITS-1:0] spk_lky_f ; 
logic [DWIDTH-1:0] volt_out_lky_f [NUM_UNITS] ;
logic [DWIDTH-1:0] volt_lky_f_mem [NUM_UNITS] ; // saved output voltages, one per time step

// Linear layer bias, one per output neuron: stored WWIDTH bits, sign-extended
logic [WWIDTH-1:0] lin_bias_w [0:NUM_UNITS-1];
initial begin
	$readmemh({LIN_DIR, "lin_b.txt"}, lin_bias_w);
end
logic [DWIDTH-1:0] lin_bias [NUM_UNITS];
for (genvar i = 0; i < NUM_UNITS; i++) begin : gen_bias
	assign lin_bias[i] = DWIDTH'($signed(lin_bias_w[i]));
end

// Generate 10 memory-accumulator pairs
for (genvar i = 0; i < NUM_UNITS; i++) begin : gen_accum

    weight_mem #(
        .BLOCK_SIZE(6),
        .DWIDTH(3*WWIDTH),
        .NEURON_COUNT(NUM_WINDOWS),
        .FILE_PATH({LIN_DIR, "lin_w", 8'(8'd48 + i), ".txt"})  // lin_w<i>.txt
    ) mem_weights (
        .rd_addr(rd_addr_w),
        .rd_en(rd_en_w),
        .rd_data(rd_data_w[i]),
        .*
    );

    accumulator #(
        .DWIDTH(DWIDTH)
    ) accum1 (
        .weight_one(weight_one[i]),
        .weight_two(weight_two[i]),
        .weight_three(weight_three[i]),
        .valid(valid_lin),
        .clear(ts_done),
        .bias(lin_bias[i]),
        .sum_o(sum_o_lin[i]),
        .*
    );
    
	lky_neuron # (
		.DWIDTH(DWIDTH), 
		.THRESH(1 << FRAC)
		) lky_f (
		.curr_in(sum_o_lin[i]),
		.volt_in(first_ts ? '0 : volt_lky_f_mem[i]), // step 1: start from 0
		.spk(spk_lky_f[i]), 
		.volt_out(volt_out_lky_f[i]),
		.*
		); 

    // Select the channel weights and sign-extend them to the datapath width
    assign weight_one[i]   = DWIDTH'($signed(rd_data_w[i][WWIDTH-1:0]));           // channel 0
    assign weight_two[i]   = DWIDTH'($signed(rd_data_w[i][2*WWIDTH-1:WWIDTH]));    // channel 1
    assign weight_three[i] = DWIDTH'($signed(rd_data_w[i][3*WWIDTH-1:2*WWIDTH]));  // channel 2

end


// STAGE FOUR: LKY_F
//
// Runs once per time step. In the ts_done cycle the accumulators hold the full
// sum, so the final neurons see volt_lky_f_mem + sum. That new voltage is saved,
// the spikes (or no spikes) are registered out with a one-cycle valid pulse, and
// the accumulators clear at the same edge. The window pointers have already
// wrapped back to 0 for the next time step.
always_ff @(posedge clk) begin 
	if (!reset) begin 
		for (int i=0; i<NUM_UNITS; i++) begin 
			volt_lky_f_mem[i] <= 0; 
		end
		spk_out_lky_f <= 0; 
		spk_out_valid_f <= 0; 
	end
	else begin 
		spk_out_valid_f <= ts_done; 
		if (ts_done) begin 
			for (int i=0; i<NUM_UNITS; i++) begin 
				volt_lky_f_mem[i] <= volt_out_lky_f[i]; 
			end
			spk_out_lky_f <= spk_lky_f; 
		end
	end
end


endmodule : snn_top
