/*
 * nz_mcp4461.v - one quad digipot, as the host sees it over I2C
 * Ported from NeuronZero fpga_cyd/src/mcp4461_model.v (MIT, Gavin Tan),
 * trimmed for silicon area: the four volatile wipers are stored; the
 * non-volatile copies (02h,03h,08h,09h) read back mid-scale (128), TCON0/1
 * (04h,0Ah) read 0x1FF and STATUS (05h) reads 0; writes to them are
 * acknowledged and ignored.
 *
 * Command byte: AD3 AD2 AD1 AD0 C1 C0 D9 D8
 *   C = 00  write: next byte is D7..D0, {D8,D7..D0} -> AD, clamped to 256
 *   C = 01  increment the volatile wiper at AD (max 256)
 *   C = 10  decrement it (min 0)
 *   C = 11  read: AD becomes the read pointer; a read returns {7'b0,D8}
 *           then D7..D0
 * Volatile wipers 00h,01h,06h,07h are channels 0-3, reset to 128.
 */
`default_nettype none

module nz_mcp4461 #(
    parameter integer HAS_INCDEC = 1   // C=01/10 increment/decrement
) (
    input  wire        clk,
    input  wire        rst,
    input  wire        sel,
    input  wire        start,
    input  wire        wr,
    input  wire        first,
    input  wire [7:0]  wr_data,
    input  wire        rd,
    output wire [7:0]  rd_data,
    output wire [35:0] wipers      // {ch3, ch2, ch1, ch0}, 9 bits each
);
    reg [8:0] vol0, vol1, vol2, vol3;
    reg [3:0] cmd_addr;
    reg       cmd_d8;
    reg       expect_data;
    reg [3:0] rd_ptr;
    reg       rd_low;

    assign wipers = {vol3, vol2, vol1, vol0};

    // register address -> {valid, channel}
    function [2:0] vol_ch(input [3:0] a);
        case (a)
            4'h0: vol_ch = 3'b100; 4'h1: vol_ch = 3'b101;
            4'h6: vol_ch = 3'b110; 4'h7: vol_ch = 3'b111;
            default: vol_ch = 3'b000;
        endcase
    endfunction

    function [8:0] vol_of(input [1:0] ch, input [8:0] v0, input [8:0] v1,
                          input [8:0] v2, input [8:0] v3);
        case (ch)
            2'd0: vol_of = v0; 2'd1: vol_of = v1;
            2'd2: vol_of = v2; default: vol_of = v3;
        endcase
    endfunction

    wire [3:0] addr  = wr_data[7:4];
    wire [1:0] cmd   = wr_data[3:2];
    wire [2:0] rd_v  = vol_ch(rd_ptr);
    wire [2:0] cmd_v = vol_ch(cmd_addr);
    wire [2:0] new_v = vol_ch(addr);
    wire [8:0] data9 = ({cmd_d8, wr_data} > 9'd256) ? 9'd256 : {cmd_d8, wr_data};
    wire [8:0] cur   = vol_of(new_v[1:0], vol0, vol1, vol2, vol3);

    reg [8:0] rd_word;
    always @(*) begin
        if (rd_v[2]) rd_word = vol_of(rd_v[1:0], vol0, vol1, vol2, vol3);
        else case (rd_ptr)
            4'h2, 4'h3, 4'h8, 4'h9: rd_word = 9'd128;   // NV copies
            4'h4, 4'hA:             rd_word = 9'h1FF;   // TCON0/1
            default:                rd_word = 9'd0;
        endcase
    end
    assign rd_data = rd_low ? rd_word[7:0] : {7'd0, rd_word[8]};

    // one channel update per clock: write, increment or decrement
    reg       upd;
    reg [1:0] upd_ch;
    reg [8:0] upd_val;
    always @(*) begin
        upd = 1'b0; upd_ch = 2'd0; upd_val = 9'd0;
        if (sel && wr) begin
            if (expect_data && !first) begin
                upd = cmd_v[2]; upd_ch = cmd_v[1:0]; upd_val = data9;
            end else if (HAS_INCDEC != 0 && cmd == 2'b01 && new_v[2] && cur < 9'd256) begin
                upd = 1'b1; upd_ch = new_v[1:0]; upd_val = cur + 9'd1;
            end else if (HAS_INCDEC != 0 && cmd == 2'b10 && new_v[2] && cur > 9'd0) begin
                upd = 1'b1; upd_ch = new_v[1:0]; upd_val = cur - 9'd1;
            end
        end
    end

    always @(posedge clk) begin
        if (rst) begin
            vol0 <= 9'd128; vol1 <= 9'd128; vol2 <= 9'd128; vol3 <= 9'd128;
            cmd_addr <= 4'd0; cmd_d8 <= 1'b0; expect_data <= 1'b0;
            rd_ptr <= 4'd0; rd_low <= 1'b0;
        end else begin
            if (start) begin
                expect_data <= 1'b0;
                rd_low      <= 1'b0;
            end
            if (upd) begin
                case (upd_ch)
                    2'd0: vol0 <= upd_val;
                    2'd1: vol1 <= upd_val;
                    2'd2: vol2 <= upd_val;
                    default: vol3 <= upd_val;
                endcase
            end
            if (sel && wr) begin
                if (expect_data && !first) begin
                    expect_data <= 1'b0;
                end else if (cmd == 2'b00) begin
                    cmd_addr <= addr; cmd_d8 <= wr_data[0];
                    expect_data <= 1'b1;
                end else if (cmd == 2'b11) begin
                    rd_ptr <= addr;
                    rd_low <= 1'b0;
                end
            end else if (sel && rd) begin
                rd_low <= ~rd_low;
            end
        end
    end
endmodule

`default_nettype wire
