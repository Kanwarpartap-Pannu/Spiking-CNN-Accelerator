// UART transmitter, 8N1 (1 start bit, 8 data bits LSB first, 1 stop bit).
//
// Valid/ready handshake: a byte is taken when valid && ready, then sent over
// 10 * CLKS_PER_BIT clocks. tx is a register (no glitches on the pin) and
// idles high.

module uart_tx #(
	parameter int CLKS_PER_BIT = 868     // clock frequency / baud rate (100 MHz / 115200)
	)(
	input  logic clk,
	input  logic rst,                    // active low

	input  logic [7:0] data,
	input  logic valid,
	output logic ready,

	output logic tx
	);

	localparam int CW = $clog2(CLKS_PER_BIT + 1);
	localparam logic [CW-1:0] FULL = CW'(CLKS_PER_BIT - 1);

	logic busy;
	logic [9:0] frame;                   // {stop, data[7:0], start}, shifted out LSB first
	logic [3:0] nbit;
	logic [CW-1:0] cnt;

	assign ready = !busy;

	always_ff @(posedge clk) begin
		if (!rst) begin
			busy <= 1'b0;
			frame <= '1;
			nbit <= '0;
			cnt <= '0;
			tx <= 1'b1;
		end
		else if (!busy) begin
			tx <= 1'b1;
			if (valid) begin
				frame <= {1'b1, data, 1'b0};
				busy <= 1'b1;
				nbit <= '0;
				cnt <= '0;
			end
		end
		else begin
			tx <= frame[0];
			if (cnt == FULL) begin
				cnt <= '0;
				frame <= {1'b1, frame[9:1]};
				if (nbit == 4'd9) busy <= 1'b0;
				else nbit <= nbit + 1;
			end
			else cnt <= cnt + 1;
		end
	end

endmodule : uart_tx
