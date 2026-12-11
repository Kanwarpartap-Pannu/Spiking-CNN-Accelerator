// fpga_top: the SNN behind a UART, for the board.
//
// Protocol (8N1, BAUD):
//   host -> FPGA : 784 bytes, one 28x28 image, row-major, 0-255 per pixel.
//                  After the last byte the FPGA runs a forward pass of NUM_STEPS
//                  time steps on its own.
//   FPGA -> host : 11 bytes when the pass is done:
//                    byte 0     prediction (0-9)
//                    bytes 1-10 spike count of output neurons 0..9
//
// Bytes that arrive while a forward pass is running are dropped, so the host
// should wait for the 11-byte reply before sending the next image. The reply
// is latched, so the next image can start arriving while it is still being sent.
//
// LEDs: led_pred shows the last prediction, led_busy is on during a pass.
//
// The weights come from $readmemh files (rtl/utils/export/, written by
// model/export_rtl.py); add them to the FPGA project so the memories are
// initialized at configuration.

`include "fixed_point.svh"   // SNN_NUM_STEPS, written by model/export_rtl.py

module fpga_top #(
	parameter int CLK_FREQ   = 100_000_000,
	parameter int BAUD       = 115_200,
	parameter int NUM_STEPS  = `SNN_NUM_STEPS,   // time steps per image (2)
	parameter int DIMENSIONS = 28
	)(
	input  logic clk,
	input  logic rst_n,                  // active low reset (button)
	input  logic uart_rx,                // from the host
	output logic uart_tx,                // to the host
	output logic [3:0] led_pred,
	output logic led_busy
	);

	localparam int CLKS_PER_BIT = CLK_FREQ / BAUD;
	localparam int NUM_PIX = DIMENSIONS*DIMENSIONS;
	localparam int PIX_W = $clog2(NUM_PIX);
	localparam logic [PIX_W-1:0] LAST_PIX = PIX_W'(NUM_PIX-1);
	localparam int NUM_RESP = 11;

	// ---- UART receive -----------------------------------------------------------------
	logic [7:0] rx_data;
	logic rx_valid;

	uart_rx #(
		.CLKS_PER_BIT(CLKS_PER_BIT)
		) u_rx (
		.clk(clk),
		.rst(rst_n),
		.rx(uart_rx),
		.data(rx_data),
		.valid(rx_valid)
		);

	// ---- image load: count pixels, start the pass after the last one ---------------------
	logic start;
	logic busy;
	logic done;
	logic [3:0] prediction;
	logic [9:0][7:0] spk_count;

	logic send_valid;                    // pixel goes into pixel_mem
	logic [PIX_W-1:0] rx_cnt;            // pixels received for the current image
	assign send_valid = rx_valid && !busy && !start;

	always_ff @(posedge clk) begin
		if (!rst_n) begin
			rx_cnt <= '0;
			start <= 1'b0;
		end
		else begin
			start <= 1'b0;
			if (send_valid) begin
				if (rx_cnt == LAST_PIX) begin
					rx_cnt <= '0;
					start <= 1'b1;           // last pixel is written this cycle, run next cycle
				end
				else rx_cnt <= rx_cnt + 1;
			end
		end
	end

	// ---- the SNN ---------------------------------------------------------------------------
	sys_top #(
		.DIMENSIONS(DIMENSIONS)
		) sys (
		.clk(clk),
		.rst(rst_n),
		.pixel_in(rx_data),
		.send_valid(send_valid),
		.start(start),
		.num_steps(8'(NUM_STEPS)),
		.busy(busy),
		.done(done),
		.prediction(prediction),
		.spk_count(spk_count)
		);

	// ---- reply: prediction + 10 spike counts --------------------------------------------------
	logic [7:0] resp [0:NUM_RESP-1];
	logic [3:0] resp_idx;
	logic sending;
	logic tx_ready;

	always_ff @(posedge clk) begin
		if (!rst_n) begin
			sending <= 1'b0;
			resp_idx <= '0;
			led_pred <= '0;
			for (int i=0; i<NUM_RESP; i++) resp[i] <= '0;
		end
		else if (done) begin
			resp[0] <= {4'b0, prediction};
			for (int i=0; i<10; i++) resp[i+1] <= spk_count[i];
			led_pred <= prediction;
			resp_idx <= '0;
			sending <= 1'b1;
		end
		else if (sending && tx_ready) begin   // uart_tx takes resp[resp_idx] this cycle
			if (resp_idx == 4'(NUM_RESP-1)) sending <= 1'b0;
			else resp_idx <= resp_idx + 1;
		end
	end

	uart_tx #(
		.CLKS_PER_BIT(CLKS_PER_BIT)
		) u_tx (
		.clk(clk),
		.rst(rst_n),
		.data(resp[resp_idx]),
		.valid(sending),
		.ready(tx_ready),
		.tx(uart_tx)
		);

	assign led_busy = busy;

endmodule : fpga_top
