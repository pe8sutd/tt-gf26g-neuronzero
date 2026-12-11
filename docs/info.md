<!---
This file is used to generate your project datasheet. Please fill in the information below and delete any unused
sections.
-->

## How it works

This chip replaces the CMOD A7 FPGA of [NeuronZero](https://github.com/GavinnnTann/NeuronZero) (MIT, Gavin Tan): a single 9-input neuron that the ESP32 "CYD" (ESP32-2432S028R) programs and reads over the relay board's connector. The ESP32 firmware cannot tell the chip from the relay board or the FPGA emulator:

- **I2C 0x20 - MCP23017**: GPA0-GPA7 are pixels P0-P7, GPB0 is P8. IODIRA/B power up as 0xFF (inputs), so no pixel reaches the neuron until the host makes the pins outputs. GPIO writes land in OLAT, the pointer auto-increments (wraps after 0x15, IOCON.SEQOP freezes it).
- **I2C 0x2C, 0x2D, 0x2E - three MCP4461 quad digipots**: twelve 9-bit wiper codes (0-256, reset 128). 0x2C holds W1-W4, 0x2D W5-W8, 0x2E W9, BC, BM, BF on volatile wiper registers 00h, 01h, 06h, 07h. Write (C=00), increment (01), decrement (10) and read (11, two bytes after a repeated START) are supported.
- **MATCH_N** goes low when the summing node is above mid-rail:

  `z = sum over lit P(i) of (W(i)-128) + 8(BC-128) + 2(BM-128) + (BF-128)`, match = `z > 0`

The I2C target (3-sample glitch filter, open-drain SDA) and the register models are ported from `fpga_cyd/src`. The node is computed with one 13-bit adder over 12 clocks (1 us at 12 MHz) instead of a combinational tree; the relay timing and the pot-error model of the FPGA emulator are not included (ideal pots, `POT_ERRORS = 0`).

**Tile budget.** The taped-out build is one 1x1 GF180 tile, so it is built with `HAS_UART = 0`, `HAS_SELF = 0` and `HAS_INCDEC = 0` in `src/project.v`: only the interface the CYD firmware (`board.h`) uses is kept, namely MCP4461 write and read, MCP23017 configure/present, and MATCH. The full version with the `fpga/` UART protocol (`AA lo hi` -> `55 match z0 z1 z2 xor` at 115200 baud on ui[3]/uo[4]), the SELFTEST pin and MCP4461 increment/decrement is on the `full-1x2` branch, which passes GDS, precheck and the gate-level test at 1x2.

Verification: the RTL passes all 11,776 golden frames of the upstream testbench (23 programs x 512 inputs: wiper readback, z and MATCH) in both builds (`test/golden`, `+lean` for this one), plus the cocotb tests of the CYD protocol and the neuron, at RTL and gate level.

## How to test

1. Clock 12 MHz, reset low then high.
2. Before connecting the ESP32, MATCH_N (uo[0]) is high and MATCH (uo[1]) low: all wipers reset to 128, so z = 0.
3. With any I2C master at 100-400 kHz: probe 0x20/0x2C/0x2D/0x2E, write `00 00 FE` to 0x20, write a program to the pots and a frame `12 lo hi` to 0x20, and read MATCH_N.
4. With the ESP32 CYD: build the firmware with `-D POT_P1_P2_SWAPPED=0` (as for the FPGA emulator), wire as below and power up. The CYD detects 0x20/0x2C/0x2D/0x2E, configures the expander, calibrates through MATCH and runs SCAN, 3x3, FEAT, Snake and Flappy.

## External hardware

ESP32-2432S028R ("CYD"), connected to the TT demo board PMOD headers:

| Signal | CYD | Chip | Notes |
|---|---|---|---|
| GND | CN1/P3 GND | GND | common ground, connect first |
| SDA | GPIO22 (CN1) | uio[0] | open drain, 4.7 kOhm pull-up to 3.3 V |
| SCL | GPIO27 (CN1) | ui[0] | 4.7 kOhm pull-up to 3.3 V |
| MATCH_N | GPIO35 (P3) | uo[0] | low = match, push-pull |
| 3.3 V | CN1 3.3V | not connected | each board has its own supply |

Optional: an LED on uo[1] (MATCH). uo[2] shows that the CYD has configured the pixel pins, uo[5] shows I2C activity and uo[6] the sign of z.
