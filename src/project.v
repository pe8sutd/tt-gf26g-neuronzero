/*
 * Copyright (c) 2026 pe8sutd
 * SPDX-License-Identifier: Apache-2.0
 *
 * NeuronZero on Tiny Tapeout GF180 (TTGF26g)
 * -------------------------------------------------------------------
 * Replaces the CMOD A7 FPGA of NeuronZero (github.com/GavinnnTann/NeuronZero,
 * MIT) with an ASIC. The ESP32 "CYD" host sees exactly the relay board
 * connector the FPGA emulated (fpga_cyd/):
 *
 *   I2C 0x20       MCP23017  - GPA0-7 = pixels P0-P7, GPB0 = P8
 *   I2C 0x2C-0x2E  MCP4461 x3 - twelve 9-bit wiper codes W1-W9, BC, BM, BF
 *   MATCH_N        low when z > 0 (the output relay K10 has pulled in)
 *
 *   z = sum over lit P(i) of (W(i)-128) + 8(BC-128) + 2(BM-128) + (BF-128)
 *
 * and, as in fpga/ (the UART neuron), a PC can classify a frame over UART:
 *   in : 0xAA, pixel[7:0], {7'b0, pixel[8]}
 *   out: 0x55, {7'b0, match}, z[7:0], z[15:8], z[23:16] (sign-extended), xor
 *
 * Pins
 *   ui[0]   SCL           from CYD GPIO27 (4.7k pull-up to 3.3 V)
 *   ui[2]   SELFTEST      rising edge: digit-0 program on the ring "0";
 *                         next press: the same program on a "1" (reject)
 *   ui[3]   UART_RX       115200 8N1 from PC / RP2040
 *   uio[0]  SDA           open drain, to CYD GPIO22 (4.7k pull-up to 3.3 V)
 *   uo[0]   MATCH_N       to CYD GPIO35, low = match
 *   uo[1]   MATCH         high = match (LED)
 *   uo[2]   CONFIGURED    the host has made all nine pixel pins outputs
 *   uo[3]   SELFTEST_ON   the self-test program is being shown
 *   uo[4]   UART_TX       115200 8N1 to PC / RP2040
 *   uo[5]   I2C_BUSY      an I2C transaction addresses this chip
 *   uo[6]   Z_NEG         sign of z
 *   uo[7]   0
 */

`default_nettype none

module tt_um_pe8sutd_neuronzero #(
    parameter integer CLK_HZ   = 12000000,
    parameter integer BAUD     = 115200,
    parameter integer HAS_UART = 0,      // fpga/ UART link on ui[3]/uo[4]
    parameter integer HAS_SELF = 0,      // SELFTEST pin
    parameter integer HAS_INCDEC = 0     // MCP4461 increment/decrement
) (
    input  wire [7:0] ui_in,    // Dedicated inputs
    output wire [7:0] uo_out,   // Dedicated outputs
    input  wire [7:0] uio_in,   // IOs: Input path
    output wire [7:0] uio_out,  // IOs: Output path
    output wire [7:0] uio_oe,   // IOs: Enable path (active high: 0=input, 1=output)
    input  wire       ena,      // always 1 when the design is powered, so you can ignore it
    input  wire       clk,      // clock
    input  wire       rst_n     // reset_n - low to reset
);
    // Synchronous, registered reset.
    reg rst;
    always @(posedge clk) rst <= ~rst_n;

    // ---------------- I2C: four devices on two pins ----------------
    wire       sda_oe, start, stop, wr, first, rd, i2c_busy;
    wire [1:0] dev;
    wire [7:0] wr_data;
    reg  [7:0] rd_data;

    nz_i2c_target u_i2c (
        .clk(clk), .rst(rst), .scl_i(ui_in[0]), .sda_i(uio_in[0]),
        .sda_oe_o(sda_oe), .start_o(start), .stop_o(stop), .dev_o(dev),
        .wr_o(wr), .first_o(first), .wr_data_o(wr_data),
        .rd_o(rd), .rd_data_i(rd_data), .busy_o(i2c_busy));

    wire [8:0] gpio_pixels;
    wire       configured;
    wire [7:0] rd_gpio;
    nz_mcp23017 u_gpio (
        .clk(clk), .rst(rst), .sel(dev == 2'd0), .wr(wr), .first(first),
        .wr_data(wr_data), .rd(rd), .rd_data(rd_gpio),
        .pixels(gpio_pixels), .configured(configured));

    wire [35:0] wip0, wip1, wip2;
    wire [7:0]  rd_pot0, rd_pot1, rd_pot2;
    nz_mcp4461 #(.HAS_INCDEC(HAS_INCDEC)) u_pot0 (
        .clk(clk), .rst(rst), .sel(dev == 2'd1), .start(start), .wr(wr),
        .first(first), .wr_data(wr_data), .rd(rd), .rd_data(rd_pot0),
        .wipers(wip0));
    nz_mcp4461 #(.HAS_INCDEC(HAS_INCDEC)) u_pot1 (
        .clk(clk), .rst(rst), .sel(dev == 2'd2), .start(start), .wr(wr),
        .first(first), .wr_data(wr_data), .rd(rd), .rd_data(rd_pot1),
        .wipers(wip1));
    nz_mcp4461 #(.HAS_INCDEC(HAS_INCDEC)) u_pot2 (
        .clk(clk), .rst(rst), .sel(dev == 2'd3), .start(start), .wr(wr),
        .first(first), .wr_data(wr_data), .rd(rd), .rd_data(rd_pot2),
        .wipers(wip2));

    always @(*) begin
        case (dev)
            2'd0:    rd_data = rd_gpio;
            2'd1:    rd_data = rd_pot0;
            2'd2:    rd_data = rd_pot1;
            default: rd_data = rd_pot2;
        endcase
    end

    // 0x2C: W1-W4, 0x2D: W5-W8, 0x2E: W9, BC, BM, BF
    wire [107:0] codes = {wip2, wip1, wip0};

    // ---------------- self-test (the FPGA's BTN1) ----------------
    reg  demo, demo_alt;
    wire uart_frame;
    generate if (HAS_SELF != 0) begin : g_self
    // Sampled every 2^15 clocks (~2.7 ms at 12 MHz) to debounce a button.
    reg [14:0] slow_cnt;
    reg [2:0]  btn_sync;
    reg        btn_slow, btn_prev;
    always @(posedge clk) begin
        if (rst) begin
            slow_cnt <= 15'd0; btn_sync <= 3'd0; btn_slow <= 1'b0;
            btn_prev <= 1'b0; demo <= 1'b0; demo_alt <= 1'b0;
        end else begin
            btn_sync <= {btn_sync[1:0], ui_in[2]};
            slow_cnt <= slow_cnt + 15'd1;
            if (slow_cnt == 15'h7FFF) begin
                btn_prev <= btn_slow;
                btn_slow <= btn_sync[2];
            end
            if (btn_slow && !btn_prev && slow_cnt == 15'd0) begin
                demo_alt <= demo ? ~demo_alt : 1'b0;
                demo     <= 1'b1;
            end else if (wr || uart_frame) begin
                demo     <= 1'b0;            // a host takes over
            end
        end
    end
    end else begin : g_noself
    always @(posedge clk) begin demo <= 1'b0; demo_alt <= 1'b0; end
    end endgenerate

    // ---------------- pixel source ----------------
    wire [8:0] uart_pixels;
    reg        use_uart;
    always @(posedge clk) begin
        if (rst) use_uart <= 1'b0;
        else if (uart_frame) use_uart <= 1'b1;
        else if (wr && !first && dev == 2'd0) use_uart <= 1'b0;
    end

    localparam [8:0] RING = 9'b111101111;   // a "0"
    localparam [8:0] BAR  = 9'b010010010;   // a "1"
    wire [8:0] pixels = demo     ? (demo_alt ? BAR : RING) :
                        use_uart ? uart_pixels : gpio_pixels;

    // ---------------- the neuron ----------------
    wire               match, done;
    wire signed [12:0] z;
    nz_neuron u_neuron (
        .clk(clk), .rst(rst), .pixels(pixels), .codes(codes), .demo(demo),
        .match(match), .z(z), .done(done));

    // ---------------- UART link (fpga/ protocol) ----------------
    wire uart_tx;
    generate if (HAS_UART != 0) begin : g_uart
    nz_uart_link #(.CLK_HZ(CLK_HZ), .BAUD(BAUD)) u_link (
        .clk(clk), .rst(rst), .rx(ui_in[3]), .tx(uart_tx),
        .frame(uart_frame), .pixels(uart_pixels),
        .done(done), .match(match), .z(z));
    end else begin : g_nouart
    assign uart_tx = 1'b1; assign uart_frame = 1'b0; assign uart_pixels = 9'd0;
    end endgenerate

    // ---------------- outputs ----------------
    assign uo_out  = {1'b0, z[12], i2c_busy, uart_tx, demo, configured,
                      match, ~match};
    assign uio_out = 8'b0;                  // SDA only ever pulls low
    assign uio_oe  = {7'b0, sda_oe};

    wire _unused = &{ena, ui_in[7:1], uio_in[7:1], stop, done, 1'b0};
endmodule

`default_nettype wire
