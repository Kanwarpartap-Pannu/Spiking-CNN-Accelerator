module sliding_window # (
	parameter int DIMENSIONS = 10

	)(

	input logic clk,
	input logic reset,

	input logic spk_in,
	input logic spk_valid,

	output logic [24:0] window_o,
	output logic window_valid,
	output logic [9:0] window_idx


	);

	localparam int PW = $clog2(DIMENSIONS);
	localparam logic [PW-1:0] LAST = PW'(DIMENSIONS-1);

	// spk_mem[0] is the row being filled, spk_mem[1..4] are the four rows above it
	logic [DIMENSIONS-1:0] spk_mem [0:4] ;

	logic [PW-1:0] row_ptr; // image row of the incoming spike (0 .. DIMENSIONS-1)
	logic [PW-1:0] col_ptr; // image column of the incoming spike

	// current row with the incoming spike already in place, so the window
	// ending at this column is available in the same cycle the spike arrives
	logic [DIMENSIONS-1:0] row_now;
	always_comb begin
		row_now = spk_mem[0];
		row_now[col_ptr] = spk_in;
	end

	// last pixel of the image = end of the time step
	logic last_pixel;
	assign last_pixel = (row_ptr == LAST) && (col_ptr == LAST);

	always_ff @(posedge clk) begin
		if (!reset) begin
			row_ptr <= 0;
			col_ptr <= 0;
			window_idx <= 0;
		end

		else if (spk_valid) begin
			spk_mem[0][col_ptr] <= spk_in;

			if (col_ptr == LAST) begin
				for (int i=1; i<4; i++) begin
					spk_mem[i+1] <= spk_mem[i];
				end
				spk_mem[1] <= row_now;

				col_ptr <= 0;
				row_ptr <= last_pixel ? 0 : row_ptr + 1;
			end
			else begin
				col_ptr <= col_ptr + 1;
			end

			// window index counts windows within one time step, back to 0 after the last one
			if (window_valid) begin
				window_idx <= last_pixel ? 0 : window_idx + 1;
			end
		end
	end

	// bit 0 = top-left of the window, bit 24 = bottom-right (row-major, same as before)
	always_comb begin
		window_valid = spk_valid && (row_ptr >= 4) && (col_ptr >= 4);
		window_o = '0;
		if (col_ptr >= 4) begin
			for (int m=0; m<5; m++) begin       // m = 0 is the bottom (current) row
				for (int j=0; j<5; j++) begin   // j = 0 is the leftmost column
					window_o[(4-m)*5 + j] = (m == 0) ? row_now[col_ptr - 4 + j] : spk_mem[m][col_ptr - 4 + j];
				end
			end
		end
	end


endmodule : sliding_window
