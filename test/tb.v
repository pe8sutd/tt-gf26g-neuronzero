`default_nettype none
`timescale 1ns / 1ps

/* Testbench for tt_um_pe8sutd_neuronzero, driven by test.py (cocotb).
   SDA is modelled as an open-drain bus with a pull-up: it is low when the
   cocotb I2C master pulls it (master_low) or the chip does (uio_oe[0]). */
module tb ();

  initial begin
    $dumpfile("tb.fst");
    $dumpvars(0, tb);
    #1;
  end

  reg clk;
  reg rst_n;
  reg ena;
  reg scl;          // ui[0]
  reg selftest;     // ui[2]
  reg uart_rx;      // ui[3]
  reg master_low;   // the I2C master pulls SDA low
  wire [7:0] uo_out;
  wire [7:0] uio_out;
  wire [7:0] uio_oe;
  wire sda = ~(master_low | (uio_oe[0] & ~uio_out[0]));
  wire [7:0] ui_in  = {4'b0, uart_rx, selftest, 1'b0, scl};
  wire [7:0] uio_in = {7'b0, sda};
  wire match_n = uo_out[0];
  wire uart_tx = uo_out[4];
`ifdef GL_TEST
  wire VPWR = 1'b1;
  wire VGND = 1'b0;
`endif

  tt_um_pe8sutd_neuronzero user_project (
`ifdef GL_TEST
      .VPWR(VPWR),
      .VGND(VGND),
`endif
      .ui_in  (ui_in),
      .uo_out (uo_out),
      .uio_in (uio_in),
      .uio_out(uio_out),
      .uio_oe (uio_oe),
      .ena    (ena),
      .clk    (clk),
      .rst_n  (rst_n)
  );

endmodule
