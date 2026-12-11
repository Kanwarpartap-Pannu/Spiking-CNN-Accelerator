// Number format (DWIDTH datapath bits, WWIDTH stored weight bits, FRAC fractional
// bits), written by model/export_rtl.py together with the weight files, so the
// RTL always matches them.
`include "fixed_point.svh"

//
// Network: Conv2d(1, NUM_CH, 5) -> Leaky -> 2x2 max pool -> Linear(NUM_CH*12*12, 10) -> Leaky
//
// The image streams in one pixel per clock. Every conv channel has its own conv
// unit and neuron, all fed by the one sliding window, so a time step takes one
// pass over the image (784 cycles) whatever NUM_CH is. The conv spikes are
// OR-pooled 2x2 and each pooled position (all channels at once) is added into
// the 10 Linear accumulators as it is produced.
module snn_top #(
	parameter int DIMENSIONS = 28, 
	// weight files written by model/export_rtl.py
	parameter CONV_DIR = "utils/export/",   // conv_w00.txt .. conv_w<NUM_CH-1>.txt: 25 weights + bias
	parameter LIN_DIR  = "utils/export/",   // lin_w0.txt .. lin_w9.txt, lin_b.txt
	parameter int NUM_CH = `SNN_CH,         // conv channels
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
	
// CONV LAYER: NUM_CH conv units on the same window, one leaky neuron each.
// Conv unit 0's valid / index / first flag stand for all of them (they are identical).
logic [DWIDTH-1:0] result_conv [NUM_CH]; 
logic result_valid_conv [NUM_CH]; 
logic [9:0] ptr_conv [NUM_CH]; 
logic first_conv [NUM_CH]; 

for (genvar c = 0; c < NUM_CH; c++) begin : gen_conv
	conv #(
		.DIMENSIONS(DIMENSIONS), 
		.DWIDTH(DWIDTH), 
		.WWIDTH(WWIDTH), 
		.FILE_PATH({CONV_DIR, "conv_w", 8'(8'd48 + c / 10), 8'(8'd48 + c % 10), ".txt"})  // conv_w<cc>.txt
		) conv_u (
			.data_i(window_o), 
			.result_o(result_conv[c]), 
			.result_valid(result_valid_conv[c]), 
			.window_idx_o(ptr_conv[c]), 
			.first_i(first_step), 
			.first_o(first_conv[c]), 
			.*
			); 
end

// STAGE TWO: CONV NEURONS 

// pipeline registers 
logic [DWIDTH-1:0] result_lky [NUM_CH];  
logic valid_lky; 
logic [9:0] ptr_lky; 
logic first_lky; 
always_ff @(posedge clk) begin 
	if (!reset) begin
		for (int c=0; c<NUM_CH; c++) result_lky[c] <= 0; 
		valid_lky <= 0; 
		ptr_lky <= 0; 
		first_lky <= 0; 
	end
	else begin 
		for (int c=0; c<NUM_CH; c++) result_lky[c] <= result_conv[c]; 
		valid_lky <= result_valid_conv[0]; 
		ptr_lky <= ptr_conv[0]; 
		first_lky <= first_conv[0]; 
	end
end

// One voltage memory for all channels: word = {channel NUM_CH-1, ..., channel 0},
// DWIDTH bits each, one word per window position. All channels use the same address.
// sized to the memory's address port: .* connections must match its width exactly
logic [MEM_AW-1:0] rd_addr; 
// read ahead; after the last window wrap to 0 so window 0 of the next time step is ready
assign rd_addr = (!reset || ptr_lky == 10'(LAST_WINDOW)) ? '0 : MEM_AW'(ptr_lky + 1'b1);
logic [MEM_AW-1:0] wr_addr; 
assign wr_addr = MEM_AW'(ptr_lky); 
logic wr_en; 
assign wr_en = valid_lky; 
logic rd_en; 
assign rd_en = (!reset) ? 1 : valid_lky; 

logic [NUM_CH*DWIDTH-1:0] wr_volt; 
logic [NUM_CH*DWIDTH-1:0] rd_volt; 
neuron_mem # (
	.DWIDTH(NUM_CH*DWIDTH), 
	.NEURON_COUNT(NUM_WINDOWS)
	) volt_mem (
	.wr_data(wr_volt), 
	.rd_data(rd_volt), 
	.* 	
		);

logic [DWIDTH-1:0] rd_volt_ch0;   // channel 0's stored voltage (checked by the testbenches)
assign rd_volt_ch0 = rd_volt[DWIDTH-1:0];

logic [NUM_CH-1:0] spk_lky; 
for (genvar c = 0; c < NUM_CH; c++) begin : gen_lky
	lky_neuron # (
		.DWIDTH(DWIDTH), 
		.THRESH(1 << FRAC)
		) lky (
		.curr_in(result_lky[c]),
		.volt_in(first_lky ? '0 : rd_volt[c*DWIDTH +: DWIDTH]), // step 1: ignore what is in memory
		.spk(spk_lky[c]), 
		.volt_out(wr_volt[c*DWIDTH +: DWIDTH]),
		.*
		); 
end

// STAGE THREE: 2x2 POOL (OR of the spikes) 
localparam int NPOS = (STRIDE/2)*(STRIDE/2);    // 144 pooled positions
localparam int POS_AW = $clog2(NPOS);
logic [NUM_CH-1:0] spk_pool; 
logic valid_pool; 
logic [POS_AW-1:0] idx_pool; 
logic first_pool; 
spike_pool #(
	.OUT(STRIDE), 
	.NUM_CH(NUM_CH)
	) pool (
	.spk_in(spk_lky), 
	.valid_in(valid_lky), 
	.first_in(first_lky), 
	.spk_out(spk_pool), 
	.valid_out(valid_pool), 
	.idx_out(idx_pool), 
	.first_out(first_pool), 
	.*
	); 

// STAGE FOUR: LIN 
//
// The pooled position addresses the weight memories this cycle; next cycle the
// weights are out and the spikes (registered here) meet them in the accumulators.
logic [NUM_CH-1:0] spk_lin; 
logic valid_lin; 
logic [POS_AW-1:0] ptr_lin;
logic first_lin; 
always_ff @(posedge clk) begin 
	if (!reset) begin 
		spk_lin<=0; 
		valid_lin<=0; 
		ptr_lin <= 0; 
		first_lin <= 0; 
	end
	else begin 
		spk_lin <= spk_pool; 
		valid_lin <= valid_pool; 
		ptr_lin <= idx_pool; 
		first_lin <= first_pool; 
	end

end	

localparam int NUM_UNITS = 10;

logic [NUM_CH-1:0] spk_data_in;
assign spk_data_in = spk_lin;

logic [POS_AW-1:0] rd_addr_w;
assign rd_addr_w = idx_pool;
logic rd_en_w;
assign rd_en_w = (!reset) ? 1'b1 : valid_pool;

// end of time step: the last pooled position is in the lin register this cycle;
// the accumulators take two cycles (their pipeline), so two cycles later
// (ts_done) every accumulator holds the full sum
logic lin_last, lin_last_q;
assign lin_last = valid_lin && (ptr_lin == POS_AW'(NPOS-1));
logic first_lin_q;
logic ts_done;
logic first_ts; // the time step that just finished was step 1
always_ff @(posedge clk) begin
	if (!reset) begin
		lin_last_q <= 0;
		first_lin_q <= 0;
		ts_done <= 0;
		first_ts <= 0;
	end
	else begin
		lin_last_q <= lin_last;
		first_lin_q <= first_lin;
		ts_done <= lin_last_q;
		first_ts <= first_lin_q;
	end
end

// Per-instance signals
// one weight_mem word per pooled position: {channel NUM_CH-1, ..., channel 0} weights,
// WWIDTH bits each (sign-extended in the accumulator)
logic [NUM_CH*WWIDTH-1:0] rd_data_w [NUM_UNITS];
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
        .DWIDTH(NUM_CH*WWIDTH),
        .NEURON_COUNT(NPOS),
        .FILE_PATH({LIN_DIR, "lin_w", 8'(8'd48 + i), ".txt"})  // lin_w<i>.txt
    ) mem_weights (
        .rd_addr(rd_addr_w),
        .rd_en(rd_en_w),
        .rd_data(rd_data_w[i]),
        .*
    );

    accumulator #(
        .DWIDTH(DWIDTH),
        .WWIDTH(WWIDTH),
        .NUM_IN(NUM_CH)
    ) accum1 (
        .weights(rd_data_w[i]),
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

end


// STAGE FIVE: LKY_F
//
// Runs once per time step. In the ts_done cycle the accumulators hold the full
// sum, so the final neurons see volt_lky_f_mem + sum. That new voltage is saved,
// the spikes (or no spikes) are registered out with a one-cycle valid pulse, and
// the accumulators clear at the same edge.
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
