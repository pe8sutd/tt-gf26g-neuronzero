/*
 * nz_mcp23017.v - the relay board's pixel expander, as the CYD sees it
 * Ported from NeuronZero fpga_cyd/src/mcp23017_model.v (MIT, Gavin Tan),
 * trimmed for silicon area: only the registers the relay board uses are
 * stored (IODIRA/B, IOCON.SEQOP, OLATA/B). Others read 0 and ignore writes.
 *
 *  - the first byte of a write sets the register pointer; each data byte
 *    writes that register and advances, wrapping after 0x15 (IOCON.SEQOP
 *    freezes it); reads advance the same way
 *  - GPIOA/GPIOB writes land in OLATA/OLATB, as on the chip
 *  - every pin powers up as an input (IODIR = 0xFF)
 * P0-P7 are GPA0-GPA7 and P8 is GPB0. An input pin reads and drives 0.
 */
`default_nettype none

module nz_mcp23017 (
    input  wire       clk,
    input  wire       rst,
    input  wire       sel,
    input  wire       wr,
    input  wire       first,
    input  wire [7:0] wr_data,
    input  wire       rd,
    output reg  [7:0] rd_data,
    output wire [8:0] pixels,      // P8..P0, 1 = lit
    output wire       configured   // the pixel pins have been made outputs
);
    localparam IODIRA = 5'h00, IODIRB = 5'h01, IOCON = 5'h0A, IOCON2 = 5'h0B,
               GPIOA  = 5'h12, GPIOB  = 5'h13, OLATA = 5'h14, OLATB  = 5'h15;

    reg [7:0] iodira, iodirb, olata, olatb;
    reg       seqop_r;                 // IOCON bit 5 (SEQOP); other IOCON bits read 0
    reg [4:0] ptr;

    wire seqop = seqop_r;
    wire [4:0] ptr_next = seqop ? ptr : (ptr == 5'h15 ? 5'h00 : ptr + 5'd1);

    always @(*) begin
        case (ptr)
            IODIRA:        rd_data = iodira;
            IODIRB:        rd_data = iodirb;
            IOCON, IOCON2: rd_data = {2'b00, seqop_r, 5'b00000};
            GPIOA:         rd_data = olata & ~iodira;
            GPIOB:         rd_data = olatb & ~iodirb;
            OLATA:         rd_data = olata;
            OLATB:         rd_data = olatb;
            default:       rd_data = 8'h00;
        endcase
    end

    assign pixels     = {olatb[0] & ~iodirb[0], olata & ~iodira};
    assign configured = (iodira == 8'h00) & ~iodirb[0];

    always @(posedge clk) begin
        if (rst) begin
            iodira <= 8'hFF; iodirb <= 8'hFF; seqop_r <= 1'b0;
            olata  <= 8'h00; olatb  <= 8'h00; ptr   <= 5'd0;
        end else if (sel && wr) begin
            if (first) begin
                ptr <= (wr_data[4:0] > 5'h15) ? 5'h00 : wr_data[4:0];
            end else begin
                case (ptr)
                    IODIRA:         iodira <= wr_data;
                    IODIRB:         iodirb <= wr_data;
                    IOCON, IOCON2:  seqop_r <= wr_data[5];
                    GPIOA, OLATA:   olata  <= wr_data;
                    GPIOB, OLATB:   olatb  <= wr_data;
                    default: ;
                endcase
                ptr <= ptr_next;
            end
        end else if (sel && rd) begin
            ptr <= ptr_next;
        end
    end
endmodule

`default_nettype wire
