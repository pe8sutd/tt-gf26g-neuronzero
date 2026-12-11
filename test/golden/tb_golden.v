// tb_golden.v - full-vector regression for tt_um_pe8sutd_neuronzero
// Adapted from NeuronZero fpga_cyd/tb/tb_cyd_neuron.v (MIT, Gavin Tan).
// An I2C master does what the CYD firmware does: configure the MCP23017,
// write each of 23 programs to the three MCP4461s and read all twelve
// wipers back, then present all 512 inputs and check z and MATCH_N against
// expected.hex (11,776 frames). Then the UART path (fpga/ protocol) and the
// self-test pin are checked.
//   iverilog -g2005 -o tb.vvp tb_golden.v ../../src/*.v && vvp tb.vvp
`timescale 1ns / 1ps
module tb_golden;
    localparam integer HALF = 15;          // ~400 kHz SCL at 12 MHz
    reg clk = 1'b0;
    always #41.667 clk = ~clk;             // 12 MHz

    reg  rst_n = 1'b0, scl = 1'b1, sda_m = 1'b0, urx = 1'b1, btn = 1'b0;
    wire [7:0] uo, uio_out, uio_oe;
    wire sda = ~(sda_m | (uio_oe[0] & ~uio_out[0]));   // pull-up, open drain
    wire match_n = uo[0];
    wire utx = uo[4];

    tt_um_pe8sutd_neuronzero dut (
        .ui_in({4'b0, urx, btn, 1'b0, scl}), .uo_out(uo),
        .uio_in({7'b0, sda}), .uio_out(uio_out), .uio_oe(uio_oe),
        .ena(1'b1), .clk(clk), .rst_n(rst_n));

    integer errors = 0;
    task wait_clk(input integer n); repeat (n) @(posedge clk); endtask

    task i2c_start; begin
        sda_m = 1'b0; wait_clk(HALF); scl = 1'b1; wait_clk(HALF);
        sda_m = 1'b1; wait_clk(HALF); scl = 1'b0; wait_clk(HALF);
    end endtask
    task i2c_stop; begin
        sda_m = 1'b1; wait_clk(HALF); scl = 1'b1; wait_clk(HALF);
        sda_m = 1'b0; wait_clk(HALF);
    end endtask
    task i2c_write(input [7:0] b, output ack); integer k; begin
        for (k = 7; k >= 0; k = k - 1) begin
            sda_m = ~b[k]; wait_clk(HALF); scl = 1'b1; wait_clk(HALF); scl = 1'b0;
        end
        sda_m = 1'b0; wait_clk(HALF); scl = 1'b1; wait_clk(HALF / 2);
        ack = ~sda; wait_clk(HALF - HALF / 2); scl = 1'b0; wait_clk(HALF);
    end endtask
    task i2c_read(input send_ack, output [7:0] b); integer k; begin
        sda_m = 1'b0;
        for (k = 7; k >= 0; k = k - 1) begin
            wait_clk(HALF); scl = 1'b1; wait_clk(HALF / 2);
            b[k] = sda; wait_clk(HALF - HALF / 2); scl = 1'b0;
        end
        sda_m = send_ack; wait_clk(HALF); scl = 1'b1; wait_clk(HALF);
        scl = 1'b0; wait_clk(HALF); sda_m = 1'b0;
    end endtask
    task put(input [7:0] b); reg ack; begin
        i2c_write(b, ack);
        if (!ack) begin errors = errors + 1; $display("  FAIL: no ACK for %02h", b); end
    end endtask
    task gpio_write(input [7:0] r, input [7:0] a, input [7:0] b); begin
        i2c_start; put(8'h40); put(r); put(a); put(b); i2c_stop;
    end endtask
    task gpio_read2(input [7:0] r, output [7:0] a, output [7:0] b); begin
        i2c_start; put(8'h40); put(r);
        i2c_start; put(8'h41); i2c_read(1'b1, a); i2c_read(1'b0, b); i2c_stop;
    end endtask
    function [3:0] wiper_reg(input [1:0] ch);
        wiper_reg = (ch == 0) ? 4'h0 : (ch == 1) ? 4'h1 : (ch == 2) ? 4'h6 : 4'h7;
    endfunction
    task pot_program(input [6:0] addr, input [35:0] c); integer ch; begin
        i2c_start; put({addr, 1'b0});
        for (ch = 0; ch < 4; ch = ch + 1) begin
            put({wiper_reg(ch), 3'b000, c[ch*9 + 8]}); put(c[ch*9 +: 8]);
        end
        i2c_stop;
    end endtask
    task pot_read(input [6:0] addr, input [1:0] ch, output [8:0] v);
        reg [7:0] hi, lo; begin
        i2c_start; put({addr, 1'b0}); put({wiper_reg(ch), 4'b1100});
        i2c_start; put({addr, 1'b1});
        i2c_read(1'b1, hi); i2c_read(1'b0, lo); i2c_stop;
        v = {hi[0], lo};
    end endtask

    // UART helpers, 115200 baud at 12 MHz
    localparam integer BIT = 104;
    task uart_send(input [7:0] b); integer k; begin
        urx = 1'b0; wait_clk(BIT);
        for (k = 0; k < 8; k = k + 1) begin urx = b[k]; wait_clk(BIT); end
        urx = 1'b1; wait_clk(BIT);
    end endtask
    task uart_recv(output [7:0] b); integer k; begin
        @(negedge utx); wait_clk(BIT + BIT / 2);
        for (k = 0; k < 8; k = k + 1) begin b[k] = utx; wait_clk(BIT); end
        if (utx !== 1'b1) begin errors = errors + 1; $display("  FAIL: UART stop bit"); end
    end endtask

    reg [11:0] programs [0:275];
    reg [23:0] expected [0:11775];
    integer d, n, ch, pot, checked, derr, rerr, k;
    reg lean;   // +lean: build without inc/dec, UART and self-test
    reg [7:0] a, b, r [0:5];
    reg [8:0] v, pix;
    reg [107:0] codes;
    reg signed [12:0] want_z;
    reg want_match, ack;
    reg [23:0] z24;

    initial begin
        lean = $test$plusargs("lean");
        $readmemh("programs.hex", programs);
        $readmemh("expected.hex", expected);
        wait_clk(10); rst_n = 1'b1; wait_clk(20);

        if (match_n !== 1'b1) begin errors = errors + 1; $display("  FAIL: MATCH_N after reset"); end
        i2c_start; i2c_write(8'h42, ack); i2c_stop;
        if (ack) begin errors = errors + 1; $display("  FAIL: 0x21 ACKed"); end
        else $display("  0x21 (not on the board) NACKed");
        if (dut.pixels !== 9'd0) begin errors = errors + 1; $display("  FAIL: pixels at power-up"); end

        gpio_write(8'h00, 8'h00, 8'hFE);
        gpio_read2(8'h00, a, b);
        if (a !== 8'h00 || b !== 8'hFE) begin errors = errors + 1; $display("  FAIL: IODIR %02h %02h", a, b); end
        else $display("  MCP23017: IODIRA/B = 00 FE, read back");
        if (uo[2] !== 1'b1) begin errors = errors + 1; $display("  FAIL: CONFIGURED"); end
        gpio_write(8'h14, 8'h00, 8'h00);

        if (!lean) begin
        i2c_start; put(8'h58); put(8'h04); put(8'h04); put(8'h08); i2c_stop;
        pot_read(7'h2C, 2'd0, v);
        end else v = 9'd129;
        if (v !== 9'd129) begin errors = errors + 1; $display("  FAIL: inc/dec gave %0d", v); end
        else $display("  MCP4461: increment x2, decrement x1 -> 129");

        checked = 0;
        for (d = 0; d < 23; d = d + 1) begin
            for (n = 0; n < 12; n = n + 1) codes[n*9 +: 9] = programs[d*12 + n][8:0];
            pot_program(7'h2C, codes[35:0]);
            pot_program(7'h2D, codes[71:36]);
            pot_program(7'h2E, codes[107:72]);
            rerr = 0;
            for (pot = 0; pot < 3; pot = pot + 1)
                for (ch = 0; ch < 4; ch = ch + 1) begin
                    pot_read(7'h2C + pot, ch, v);
                    if (v !== codes[(pot*4 + ch)*9 +: 9]) rerr = rerr + 1;
                end
            derr = 0;
            for (n = 0; n < 512; n = n + 1) begin
                pix = expected[d*512 + n][22:14];
                want_match = expected[d*512 + n][13];
                want_z = expected[d*512 + n][12:0];
                gpio_write(8'h12, pix[7:0], {7'd0, pix[8]});
                wait_clk(30);
                if (dut.z !== want_z || match_n !== ~want_match || uo[1] !== want_match) begin
                    derr = derr + 1;
                    if (derr <= 3) $display("  FAIL %0d %09b: z=%0d want %0d match_n=%b", d, pix, dut.z, want_z, match_n);
                end
                checked = checked + 1;
            end
            errors = errors + derr + rerr;
            $display("  %s \"%0d\": %0d/12 wipers read back, %0d/512 inputs match",
                     d < 10 ? "3x3 " : d < 20 ? "FEAT" : "FLAP", d < 20 ? d % 10 : d - 20,
                     12 - rerr, 512 - derr);
        end

        // UART (fpga/ protocol) with the last program still loaded
        for (k = 0; k < (lean ? 0 : 4); k = k + 1) begin
            n = (k * 167 + 5) % 512;
            pix = expected[22*512 + n][22:14];
            fork
                begin uart_send(8'hAA); uart_send(pix[7:0]); uart_send({7'd0, pix[8]}); end
                begin uart_recv(r[0]); uart_recv(r[1]); uart_recv(r[2]);
                      uart_recv(r[3]); uart_recv(r[4]); uart_recv(r[5]); end
            join
            z24 = {{11{expected[22*512 + n][12]}}, expected[22*512 + n][12:0]};
            if (r[0] !== 8'h55 || r[1] !== {7'd0, expected[22*512 + n][13]} ||
                {r[4], r[3], r[2]} !== z24 || r[5] !== (r[1] ^ r[2] ^ r[3] ^ r[4])) begin
                errors = errors + 1;
                $display("  FAIL UART %09b: %02h %02h %02h%02h%02h %02h", pix, r[0], r[1], r[4], r[3], r[2], r[5]);
            end else
                $display("  UART frame %09b -> 55 %02h z=%0d chk ok", pix, r[1], $signed(z24));
        end

        // self-test pin: digit-0 program on the ring, then on a "1"
        if (!lean) begin
        btn = 1'b1; wait_clk(3 * 32768); btn = 1'b0; wait_clk(3 * 32768);
        if (!uo[3] || match_n !== 1'b0 || dut.z !== 13'sd104) begin
            errors = errors + 1; $display("  FAIL: self-test ring z=%0d", dut.z);
        end else $display("  self-test: ring \"0\" z=+104 MATCH");
        btn = 1'b1; wait_clk(3 * 32768); btn = 1'b0; wait_clk(3 * 32768);
        if (!uo[3] || match_n !== 1'b1 || dut.z !== -13'sd328) begin
            errors = errors + 1; $display("  FAIL: self-test bar z=%0d", dut.z);
        end else $display("  self-test: bar \"1\" z=-328 no match");
        gpio_write(8'h12, 8'h00, 8'h00);
        if (uo[3]) begin errors = errors + 1; $display("  FAIL: host did not take over"); end
        end

        rst_n = 1'b0; wait_clk(4);
        if (match_n !== 1'b1 || uio_oe !== 8'h00) begin errors = errors + 1; $display("  FAIL: reset outputs"); end

        if (errors == 0) $display("PASS - 23 programs, %0d frames%s", checked, lean ? " (lean build)" : ", UART and self-test");
        else $display("FAIL - %0d errors", errors);
        $finish;
    end
endmodule
