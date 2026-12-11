// 2x2 max pool of conv-layer spikes. For spikes, max = OR.
//
// The conv windows arrive in raster order, one valid cycle per window position
// (row r, col c of the OUT x OUT conv output, OUT even), each with one spike per
// channel. The pooled output for block (r/2, c/2) is the OR of the 4 positions
// (r, c), (r, c+1), (r+1, c), (r+1, c+1):
//   even row : OR each horizontal pair into row_buf[c/2]
//   odd row  : even col: OR the pair from row_buf with this spike into pair_or
//              odd col : output pair_or | this spike, pooled index (r/2)*(OUT/2) + c/2
// One pooled output for every 4 windows, the last one in the cycle after the
// last window, so pooling adds no time to a time step.
module spike_pool #(
	parameter int OUT = 24,     // conv output size (rows = cols), even
	parameter int NUM_CH = 16
	)(
	input  logic clk,
	input  logic reset,

	input  logic [NUM_CH-1:0] spk_in,
	input  logic valid_in,
	input  logic first_in,      // window belongs to the first time step

	output logic [NUM_CH-1:0] spk_out,
	output logic valid_out,
	output logic [$clog2((OUT/2)*(OUT/2))-1:0] idx_out,   // pooled position 0 .. (OUT/2)^2-1
	output logic first_out
	);

	localparam int PO = OUT / 2;
	localparam int NPOS = PO * PO;
	localparam int CW = $clog2(OUT);
	localparam int PW = $clog2(NPOS);

	logic [CW-1:0] row, col;                // position of the incoming window
	logic [NUM_CH-1:0] row_buf [PO];        // even row: OR of each horizontal pair
	logic [NUM_CH-1:0] pair_or;             // odd row: row_buf pair OR the even column
	logic [PW-1:0] next_idx;                // pooled index of the next output

	always_ff @(posedge clk) begin
		if (!reset) begin
			row <= 0;
			col <= 0;
			next_idx <= 0;
			valid_out <= 0;
			spk_out <= 0;
			idx_out <= 0;
			first_out <= 0;
			pair_or <= 0;
		end
		else begin
			valid_out <= 0;
			if (valid_in) begin
				if (!row[0]) begin
					if (!col[0]) row_buf[col[CW-1:1]] <= spk_in;
					else         row_buf[col[CW-1:1]] <= row_buf[col[CW-1:1]] | spk_in;
				end
				else begin
					if (!col[0]) begin
						pair_or <= row_buf[col[CW-1:1]] | spk_in;
					end
					else begin
						spk_out <= pair_or | spk_in;
						valid_out <= 1;
						idx_out <= next_idx;
						first_out <= first_in;
						next_idx <= (next_idx == PW'(NPOS - 1)) ? '0 : next_idx + 1'b1;
					end
				end

				// raster order, back to (0, 0) after the last window of a time step
				if (col == CW'(OUT - 1)) begin
					col <= 0;
					row <= (row == CW'(OUT - 1)) ? '0 : row + 1'b1;
				end
				else begin
					col <= col + 1'b1;
				end
			end
		end
	end

endmodule : spike_pool
