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

The `fpga/` UART protocol is also available on the standard TT UART pins (115200 8N1): send `AA lo hi` (pixel[7:0], pixel[8]) and the chip replies `55 match z0 z1 z2 xor`, with z sign-extended to 24 bits. A UART frame takes over the pixels until the host next writes GPIO over I2C.

**SELFTEST** (like the FPGA's BTN1): a press shows the built-in digit-0 program on the ring "0" (z = +104, MATCH), the next press the same program on a "1" (z = -328, no match). Any I2C write or UART frame hands control back to the host.

Verification: the RTL passes all 11,776 golden frames of the upstream testbench (23 programs x 512 inputs: wiper readback, z and MATCH), plus cocotb tests of the CYD protocol, UART and self-test.

## How to test

1. Clock 12 MHz, reset low then high.
2. Press SELFTEST (ui[2]): MATCH (uo[1]) goes high and SELFTEST_ON (uo[3]) lights. Press again: MATCH goes low.
3. From a PC/RP2040 UART at 115200: send `AA EF 01` (ring "0") - with no program loaded (all codes 128) the reply is `55 00 00 00 00 00`.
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

Optional: an LED on uo[1] (MATCH), a push button on ui[2] (SELFTEST).
