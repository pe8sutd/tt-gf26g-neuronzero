/*
 * nz_neuron.v - the relay board's summing node and comparator
 *
 *   z = sum over lit P(i) of (W(i)-128) + 8(BC-128) + 2(BM-128) + (BF-128)
 *   match = z > 0
 *
 * The same integer as NeuronZero's relay_board_model.v (POT_ERRORS = 0)
 * and the sign test of fpga/relay_neuron.v, but computed with one 13-bit
 * adder over twelve clocks instead of a combinational tree, to fit a
 * Tiny Tapeout tile. z and match update every 12 clocks (1 us at 12 MHz);
 * done pulses when they do. With demo = 1 the codes come from the built-in
 * digit-0 program (cyd/include/programs.h, MODE_PIXELS "0").
 */
`default_nettype none

module nz_neuron (
    input  wire               clk,
    input  wire               rst,
    input  wire [8:0]         pixels,   // P8..P0
    input  wire [107:0]       codes,    // {BF, BM, BC, W9 .. W1}, 9 bits each
    input  wire               demo,
    output reg                match,
    output reg  signed [12:0] z,
    output reg                done
);
    reg [3:0] index;
    reg signed [12:0] accum;

    function [8:0] demo_code(input [3:0] i);
        case (i)
            4'd0: demo_code = 9'd96;  4'd1: demo_code = 9'd176;
            4'd2: demo_code = 9'd176; 4'd3: demo_code = 9'd240;
            4'd4: demo_code = 9'd32;  4'd5: demo_code = 9'd240;
            4'd6: demo_code = 9'd224; 4'd7: demo_code = 9'd176;
            4'd8: demo_code = 9'd128; 4'd9: demo_code = 9'd87;
            default: demo_code = 9'd128;
        endcase
    endfunction

    reg [8:0] host_code;
    always @(*) begin
        case (index)
            4'd0:  host_code = codes[  0 +: 9];
            4'd1:  host_code = codes[  9 +: 9];
            4'd2:  host_code = codes[ 18 +: 9];
            4'd3:  host_code = codes[ 27 +: 9];
            4'd4:  host_code = codes[ 36 +: 9];
            4'd5:  host_code = codes[ 45 +: 9];
            4'd6:  host_code = codes[ 54 +: 9];
            4'd7:  host_code = codes[ 63 +: 9];
            4'd8:  host_code = codes[ 72 +: 9];
            4'd9:  host_code = codes[ 81 +: 9];
            4'd10: host_code = codes[ 90 +: 9];
            default: host_code = codes[99 +: 9];
        endcase
    end

    wire [8:0]         code     = demo ? demo_code(index) : host_code;
    wire signed [12:0] centered = $signed({4'b0, code}) - 13'sd128;

    reg signed [12:0] term;
    always @(*) begin
        case (index)
            4'd9:    term = centered <<< 3;          // BC x8
            4'd10:   term = centered <<< 1;          // BM x2
            4'd11:   term = centered;                // BF x1
            default: term = pixels[index] ? centered : 13'sd0;
        endcase
    end

    wire signed [12:0] sum_next = accum + term;

    always @(posedge clk) begin
        if (rst) begin
            index <= 4'd0; accum <= 13'sd0; z <= 13'sd0;
            match <= 1'b0; done <= 1'b0;
        end else begin
            done <= 1'b0;
            if (index == 4'd11) begin
                z     <= sum_next;
                match <= (sum_next > 13'sd0);
                done  <= 1'b1;
                index <= 4'd0;
                accum <= 13'sd0;
            end else begin
                accum <= sum_next;
                index <= index + 4'd1;
            end
        end
    end
endmodule

`default_nettype wire
