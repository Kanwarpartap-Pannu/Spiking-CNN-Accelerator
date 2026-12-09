// UART receiver, 8N1 (1 start bit, 8 data bits LSB first, 1 stop bit).
//
// The rx line goes through a 2-flop synchronizer. A falling edge starts a byte;
// the start bit is checked half a bit later (so a glitch is ignored), then each
// data bit and the stop bit are sampled in the middle of the bit. valid pulses
// for one cycle with the byte. A byte whose stop bit is low (framing error) is
// dropped.

module uart_rx #(
	parameter int CLKS_PER_BIT = 868     // clock frequency / baud rate (100 MHz / 115200)
	)(
	input  logic clk,
	input  logic rst,                    // active low
	input  logic rx,

	output logic [7:0] data,
	output logic valid
	);

	localparam int CW = $clog2(CLKS_PER_BIT + 1);
	localparam logic [CW-1:0] HALF = CW'(CLKS_PER_BIT/2 - 1);
	localparam logic [CW-1:0] FULL = CW'(CLKS_PER_BIT - 1);

	typedef enum logic [1:0] {IDLE, START, DATA, STOP} state_t;
	state_t state;

	logic rx_s1, rx_s2;                  // synchronizer
	logic [CW-1:0] cnt;                  // clocks within the current bit
	logic [2:0] bit_idx;
	logic [7:0] shreg;

	always_ff @(posedge clk) begin
		if (!rst) begin
			state <= IDLE;
			rx_s1 <= 1'b1;
			rx_s2 <= 1'b1;
			cnt <= '0;
			bit_idx <= '0;
			shreg <= '0;
			data <= '0;
			valid <= 1'b0;
		end
		else begin
			rx_s1 <= rx;
			rx_s2 <= rx_s1;
			valid <= 1'b0;

			case (state)
				IDLE: begin
					cnt <= '0;
					if (!rx_s2) state <= START;
				end

				START: begin                         // wait to the middle of the start bit
					if (cnt == HALF) begin
						cnt <= '0;
						bit_idx <= '0;
						state <= rx_s2 ? IDLE : DATA;    // still low: real start bit
					end
					else cnt <= cnt + 1;
				end

				DATA: begin                          // sample each bit in its middle
					if (cnt == FULL) begin
						cnt <= '0;
						shreg <= {rx_s2, shreg[7:1]};    // LSB first
						if (bit_idx == 3'd7) state <= STOP;
						else bit_idx <= bit_idx + 1;
					end
					else cnt <= cnt + 1;
				end

				STOP: begin
					if (cnt == FULL) begin
						state <= IDLE;
						if (rx_s2) begin                 // good stop bit
							data <= shreg;
							valid <= 1'b1;
						end
					end
					else cnt <= cnt + 1;
				end

				default: state <= IDLE;
			endcase
		end
	end

endmodule : uart_rx
