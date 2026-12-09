
//======================================================
// Poisson Spike Encoder (Single Pixel)
// Generates stochastic spikes with rate proportional
// to pixel intensity using a 16-bit LFSR
// to create pseudo-random spike
//
// The LFSR only advances when en is high (one step per
// pixel sent), so the k-th pixel after power-up always
// sees the same random value. model/export_rtl.py
// copies this sequence exactly for its golden model.
//======================================================
module spike_encoder (
    input  wire       clk,
    input  wire       en,           // advance the LFSR (a pixel is being sent)
    input  wire [7:0] pixel_value,	// 0–255 intensity
    output wire       spike		// 1-bit spike output
);

    // 16-bit Fibonacci LFSR — taps: 16,14,13,11
    reg [15:0] lfsr = 16'hACE1; // Non-zero seed

    always @(posedge clk) begin
        if (en) begin
            lfsr <= {lfsr[14:0], lfsr[15] ^ lfsr[13] ^ lfsr[12] ^ lfsr[10]};  // Shift + feedback
        end
    end

    assign spike = (lfsr[15:8] < (pixel_value)); // Compare top 8 bits
    // TODO to compare max 50% do pixel_value << 1
    // TODO to compare max 25% do pixel_vlaue << 2

endmodule

