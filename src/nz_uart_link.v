/*
 * nz_uart_link.v - the fpga/ (relay_neuron_top.v) UART protocol
 * Receiver and transmitter follow NeuronZero fpga/src_main/uart_rx.v and
 * uart_tx.v (MIT, Gavin Tan): 8N1, LSB first, 2-FF synchroniser,
 * mid-start-bit check, stop-bit framing check.
 *
 *   host -> chip: 0xAA, pixel[7:0], {7'b0, pixel[8]}
 *   chip -> host: 0x55, {7'b0, match}, z[7:0], z[15:8], z[23:16], checksum
 *
 * z is sign-extended to 24 bits; checksum = XOR of bytes 1-4. z here is
 * the step count of the programmed wiper codes (see nz_neuron.v); with
 * the self-test/digit-0 program it decides exactly as fpga/ does.
 * The reply goes out after two full neuron passes on the new frame.
 */
`default_nettype none

module nz_uart_link #(
    parameter integer CLK_HZ = 12000000,
    parameter integer BAUD   = 115200
) (
    input  wire              clk,
    input  wire              rst,
    input  wire              rx,
    output reg               tx,
    output reg               frame,    // pulse: a complete frame arrived
    output reg  [8:0]        pixels,
    input  wire              done,     // neuron result update
    input  wire              match,
    input  wire signed [12:0] z
);
    localparam integer DIV  = (CLK_HZ + BAUD / 2) / BAUD;   // 104 at 12 MHz
    localparam integer HALF = DIV / 2;
    localparam integer CW   = $clog2(DIV + 1);
    localparam [CW-1:0] DIV_M1  = DIV - 1;
    localparam [CW-1:0] HALF_M1 = HALF - 1;

    // ---------------- receiver ----------------
    reg [1:0]    rsync;
    reg [1:0]    rstate;
    reg [CW-1:0] rcnt;
    reg [2:0]    rbit;
    reg [7:0]    rsh;
    reg [7:0]    rdata;
    reg          rvalid;
    wire         rxs = rsync[1];

    always @(posedge clk) begin
        if (rst) begin
            rsync <= 2'b11; rstate <= 2'd0; rcnt <= {CW{1'b0}};
            rbit <= 3'd0; rsh <= 8'd0; rdata <= 8'd0; rvalid <= 1'b0;
        end else begin
            rsync  <= {rsync[0], rx};
            rvalid <= 1'b0;
            case (rstate)
                2'd0: begin                                   // idle
                    rcnt <= {CW{1'b0}};
                    if (!rxs) rstate <= 2'd1;
                end
                2'd1: if (rcnt == HALF_M1) begin             // start bit
                    rcnt <= {CW{1'b0}};
                    if (!rxs) begin rstate <= 2'd2; rbit <= 3'd0; end
                    else rstate <= 2'd0;
                end else rcnt <= rcnt + 1'b1;
                2'd2: if (rcnt == DIV_M1) begin              // data
                    rcnt <= {CW{1'b0}};
                    rsh  <= {rxs, rsh[7:1]};
                    if (rbit == 3'd7) rstate <= 2'd3;
                    else rbit <= rbit + 3'd1;
                end else rcnt <= rcnt + 1'b1;
                default: if (rcnt == DIV_M1) begin           // stop
                    rcnt   <= {CW{1'b0}};
                    rstate <= 2'd0;
                    if (rxs) begin rdata <= rsh; rvalid <= 1'b1; end
                end else rcnt <= rcnt + 1'b1;
            endcase
        end
    end

    // ---------------- transmitter ----------------
    reg          tbusy;
    reg [CW-1:0] tcnt;
    reg [3:0]    tbit;
    reg [8:0]    tsh;          // {data, start}
    reg          tstart;
    reg [7:0]    tdata;

    always @(posedge clk) begin
        if (rst) begin
            tx <= 1'b1; tbusy <= 1'b0; tcnt <= {CW{1'b0}}; tbit <= 4'd0;
            tsh <= 9'h1FF;
        end else if (!tbusy) begin
            tx <= 1'b1;
            if (tstart) begin
                tbusy <= 1'b1; tsh <= {tdata, 1'b0}; tbit <= 4'd0;
                tcnt  <= {CW{1'b0}};
                tx    <= 1'b0;                    // start bit
            end
        end else if (tcnt == DIV_M1) begin
            tcnt <= {CW{1'b0}};
            if (tbit == 4'd9) begin               // stop bit done
                tbusy <= 1'b0;
                tx    <= 1'b1;
            end else begin
                tbit <= tbit + 4'd1;
                tsh  <= {1'b1, tsh[8:1]};
                tx   <= (tbit == 4'd8) ? 1'b1 : tsh[1];
            end
        end else tcnt <= tcnt + 1'b1;
    end

    // ---------------- frame FSM ----------------
    localparam F_SYNC = 3'd0, F_LOW = 3'd1, F_HIGH = 3'd2, F_CALC = 3'd3,
               F_SEND = 3'd4, F_WAIT = 3'd5;

    reg [2:0]  fstate;
    reg [1:0]  passes;
    reg [2:0]  idx;
    reg        res_match;
    reg [12:0] res_z;

    wire [23:0] z24 = {{11{res_z[12]}}, res_z};
    wire [7:0]  chk = {7'b0, res_match} ^ z24[7:0] ^ z24[15:8] ^ z24[23:16];

    always @(*) begin
        case (idx)
            3'd0:    tdata = 8'h55;
            3'd1:    tdata = {7'b0, res_match};
            3'd2:    tdata = z24[7:0];
            3'd3:    tdata = z24[15:8];
            3'd4:    tdata = z24[23:16];
            default: tdata = chk;
        endcase
    end

    always @(posedge clk) begin
        if (rst) begin
            fstate <= F_SYNC; pixels <= 9'd0; frame <= 1'b0; passes <= 2'd0;
            idx <= 3'd0; tstart <= 1'b0; res_match <= 1'b0; res_z <= 13'd0;
        end else begin
            frame  <= 1'b0;
            tstart <= 1'b0;
            case (fstate)
                F_SYNC: if (rvalid && rdata == 8'hAA) fstate <= F_LOW;
                F_LOW:  if (rvalid) begin pixels[7:0] <= rdata; fstate <= F_HIGH; end
                F_HIGH: if (rvalid) begin
                    pixels[8] <= rdata[0];
                    frame     <= 1'b1;
                    passes    <= 2'd0;
                    fstate    <= F_CALC;
                end
                F_CALC: if (done) begin
                    // the first pass may have started before the frame
                    if (passes == 2'd1) begin
                        res_match <= match; res_z <= z;
                        idx <= 3'd0; fstate <= F_SEND;
                    end
                    passes <= passes + 2'd1;
                end
                F_SEND: if (!tbusy && !tstart) begin
                    tstart <= 1'b1;
                    fstate <= F_WAIT;
                end
                default: if (tbusy) begin            // F_WAIT: byte started
                    if (idx == 3'd5) fstate <= F_SYNC;
                    else begin idx <= idx + 3'd1; fstate <= F_SEND; end
                end
            endcase
        end
    end
endmodule

`default_nettype wire
