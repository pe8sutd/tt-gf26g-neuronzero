/*
 * nz_i2c_target.v - byte-level I2C target answering 0x20, 0x2C, 0x2D, 0x2E
 * Ported from NeuronZero fpga_cyd/src/i2c_target.v (MIT, Gavin Tan).
 * Changes: busy_o output for a status pin; otherwise the same logic.
 *
 * Oversamples SCL and SDA with the system clock, finds START, STOP and the
 * bits, ACKs any address in the table and hands whole bytes to the device
 * models:
 *   start_o  a START or repeated START was seen
 *   stop_o   a STOP was seen
 *   dev_o    which device the current transaction addresses (0..3)
 *   wr_o     pulse: wr_data_o is the next byte the host wrote
 *   first_o  with wr_o: the first byte after the address
 *   rd_o     the device presents its byte on rd_data_i; rd_o pulses after
 *            it is captured for sending, and the device advances
 * SDA is open drain: sda_oe_o = 1 pulls the line low.
 * A level is accepted only when three samples agree, so at 12 MHz glitches
 * shorter than 250 ns are rejected and 400 kHz still gives 30 samples a bit.
 */
`default_nettype none

module nz_i2c_target #(
    parameter [6:0] ADDR0 = 7'h20,
    parameter [6:0] ADDR1 = 7'h2C,
    parameter [6:0] ADDR2 = 7'h2D,
    parameter [6:0] ADDR3 = 7'h2E
) (
    input  wire       clk,
    input  wire       rst,
    input  wire       scl_i,
    input  wire       sda_i,
    output reg        sda_oe_o,
    output reg        start_o,
    output reg        stop_o,
    output reg  [1:0] dev_o,
    output reg        wr_o,
    output reg        first_o,
    output reg  [7:0] wr_data_o,
    output reg        rd_o,
    input  wire [7:0] rd_data_i,
    output wire       busy_o
);
    // --- synchronise and filter ---
    reg [2:0] scl_sync, sda_sync;
    reg       scl, sda, scl_q, sda_q;
    always @(posedge clk) begin
        if (rst) begin
            scl_sync <= 3'b111; sda_sync <= 3'b111;
            scl <= 1'b1; sda <= 1'b1; scl_q <= 1'b1; sda_q <= 1'b1;
        end else begin
            scl_sync <= {scl_sync[1:0], scl_i};
            sda_sync <= {sda_sync[1:0], sda_i};
            if (scl_sync == 3'b111) scl <= 1'b1;
            if (scl_sync == 3'b000) scl <= 1'b0;
            if (sda_sync == 3'b111) sda <= 1'b1;
            if (sda_sync == 3'b000) sda <= 1'b0;
            scl_q <= scl;
            sda_q <= sda;
        end
    end

    wire scl_rise = scl & ~scl_q;
    wire scl_fall = ~scl & scl_q;
    wire start_c  = scl & scl_q & sda_q & ~sda;   // SDA falls, SCL high
    wire stop_c   = scl & scl_q & ~sda_q & sda;   // SDA rises, SCL high

    localparam S_IDLE  = 3'd0, S_ADDR = 3'd1, S_AACK = 3'd2, S_WRITE = 3'd3,
               S_WACK  = 3'd4, S_READ = 3'd5, S_RACK = 3'd6, S_WAIT  = 3'd7;

    reg [2:0] state;
    reg [3:0] bit_cnt;
    reg [7:0] shreg;
    reg       rw;
    reg       first_byte;

    assign busy_o = (state != S_IDLE) && (state != S_WAIT) && (state != S_ADDR);

    function hit(input [6:0] a);
        hit = (a == ADDR0) | (a == ADDR1) | (a == ADDR2) | (a == ADDR3);
    endfunction

    function [1:0] which(input [6:0] a);
        which = (a == ADDR0) ? 2'd0 : (a == ADDR1) ? 2'd1 :
                (a == ADDR2) ? 2'd2 : 2'd3;
    endfunction

    always @(posedge clk) begin
        if (rst) begin
            state <= S_IDLE; bit_cnt <= 4'd0; shreg <= 8'd0; rw <= 1'b0;
            sda_oe_o <= 1'b0; start_o <= 1'b0; stop_o <= 1'b0; dev_o <= 2'd0;
            wr_o <= 1'b0; first_o <= 1'b0; wr_data_o <= 8'd0; rd_o <= 1'b0;
            first_byte <= 1'b0;
        end else begin
            start_o <= 1'b0; stop_o <= 1'b0; wr_o <= 1'b0; rd_o <= 1'b0;

            if (start_c) begin
                state <= S_ADDR; bit_cnt <= 4'd0; sda_oe_o <= 1'b0;
                start_o <= 1'b1;
            end else if (stop_c) begin
                state <= S_IDLE; sda_oe_o <= 1'b0; stop_o <= 1'b1;
            end else begin
                case (state)
                S_ADDR: if (scl_rise) begin
                    shreg   <= {shreg[6:0], sda};
                    bit_cnt <= bit_cnt + 4'd1;
                    if (bit_cnt == 4'd7) begin
                        rw <= sda;
                        if (hit(shreg[6:0])) begin
                            dev_o <= which(shreg[6:0]);
                            state <= S_AACK;
                        end else
                            state <= S_WAIT;
                    end
                end

                S_AACK: begin
                    // Pull SDA low from the 8th falling edge to the 9th.
                    if (scl_fall && !sda_oe_o) sda_oe_o <= 1'b1;
                    else if (scl_fall && sda_oe_o) begin
                        bit_cnt    <= 4'd0;
                        first_byte <= 1'b1;
                        sda_oe_o   <= 1'b0;
                        state      <= rw ? S_READ : S_WRITE;
                    end
                end

                S_WRITE: if (scl_rise) begin
                    shreg   <= {shreg[6:0], sda};
                    bit_cnt <= bit_cnt + 4'd1;
                    if (bit_cnt == 4'd7) begin
                        wr_data_o  <= {shreg[6:0], sda};
                        wr_o       <= 1'b1;
                        first_o    <= first_byte;
                        first_byte <= 1'b0;
                        state      <= S_WACK;
                    end
                end

                S_WACK: begin
                    if (scl_fall && !sda_oe_o) sda_oe_o <= 1'b1;
                    else if (scl_fall && sda_oe_o) begin
                        sda_oe_o <= 1'b0;
                        bit_cnt  <= 4'd0;
                        state    <= S_WRITE;
                    end
                end

                S_READ: begin
                    if (bit_cnt == 4'd0 && !scl) begin
                        shreg    <= rd_data_i;
                        sda_oe_o <= ~rd_data_i[7];
                        rd_o     <= 1'b1;
                        bit_cnt  <= 4'd1;
                    end else if (scl_fall && bit_cnt != 4'd0) begin
                        if (bit_cnt == 4'd8) begin
                            sda_oe_o <= 1'b0;          // release for ACK
                            state    <= S_RACK;
                        end else begin
                            sda_oe_o <= ~shreg[6];
                            shreg    <= {shreg[6:0], 1'b0};
                            bit_cnt  <= bit_cnt + 4'd1;
                        end
                    end
                end

                S_RACK: if (scl_rise) begin
                    if (sda) state <= S_WAIT;          // NACK: last byte
                    else begin
                        bit_cnt <= 4'd0;
                        state   <= S_READ;
                    end
                end

                default: ;  // S_IDLE, S_WAIT: only START/STOP matter
                endcase
            end
        end
    end
endmodule

`default_nettype wire
