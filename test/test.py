# SPDX-FileCopyrightText: © 2026 pe8sutd
# SPDX-License-Identifier: Apache-2.0
"""NeuronZero on TTGF26g: the CYD (ESP32) I2C protocol, the neuron, the
fpga/ UART protocol and the self-test pin, through the chip's pins only
(so the same test runs on the gate-level netlist).

The full 11,776-frame regression against NeuronZero's golden vectors is
test/golden/tb_golden.v (plain iverilog, see test/README.md)."""

import random

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles

# Features built in (must match HAS_UART / HAS_SELF in src/project.v)
HAS_UART = False
HAS_SELF = False
HAS_INCDEC = False

HALF = 15        # clocks per SCL half period: ~400 kHz at 12 MHz
BIT = 104        # clocks per UART bit: 115200 baud at 12 MHz

# Digit "0" (MODE_PIXELS) from NeuronZero cyd/include/programs.h
DIGIT0 = [96, 176, 176, 240, 32, 240, 224, 176, 128, 87, 128, 128]
WIPER_REG = [0x00, 0x01, 0x06, 0x07]


def node(p, codes):
    z = sum(codes[i] - 128 for i in range(9) if (p >> i) & 1)
    return z + 8 * (codes[9] - 128) + 2 * (codes[10] - 128) + (codes[11] - 128)


class I2C:
    def __init__(self, dut):
        self.d = dut

    async def w(self, n=HALF):
        await ClockCycles(self.d.clk, n)

    async def start(self):
        self.d.master_low.value = 0
        await self.w()
        self.d.scl.value = 1
        await self.w()
        self.d.master_low.value = 1
        await self.w()
        self.d.scl.value = 0
        await self.w()

    async def stop(self):
        self.d.master_low.value = 1
        await self.w()
        self.d.scl.value = 1
        await self.w()
        self.d.master_low.value = 0
        await self.w()

    async def bit(self, b):
        self.d.master_low.value = 0 if b else 1
        await self.w()
        self.d.scl.value = 1
        await self.w(HALF // 2)
        v = int(self.d.sda.value)
        await self.w(HALF - HALF // 2)
        self.d.scl.value = 0
        return v

    async def put(self, b, ack=True):
        for i in range(7, -1, -1):
            await self.bit((b >> i) & 1)
        a = await self.bit(1)
        assert a == (0 if ack else 1), f"byte {b:02x}: ACK bit {a}"

    async def get(self, ack):
        b = 0
        for _ in range(8):
            b = (b << 1) | await self.bit(1)
        await self.bit(0 if ack else 1)
        self.d.master_low.value = 0
        return b

    async def write(self, addr, data):
        await self.start()
        await self.put(addr << 1)
        for b in data:
            await self.put(b)
        await self.stop()

    async def read_pot(self, chip, ch):
        a = 0x2C + chip
        await self.start()
        await self.put(a << 1)
        await self.put((WIPER_REG[ch] << 4) | 0x0C)
        await self.start()
        await self.put((a << 1) | 1)
        hi = await self.get(True)
        lo = await self.get(False)
        await self.stop()
        return ((hi & 1) << 8) | lo

    async def program(self, codes):
        for chip in range(3):
            data = []
            for ch in range(4):
                c = codes[chip * 4 + ch]
                data += [(WIPER_REG[ch] << 4) | (c >> 8), c & 0xFF]
            await self.write(0x2C + chip, data)


async def uart_send(dut, b):
    dut.uart_rx.value = 0
    await ClockCycles(dut.clk, BIT)
    for i in range(8):
        dut.uart_rx.value = (b >> i) & 1
        await ClockCycles(dut.clk, BIT)
    dut.uart_rx.value = 1
    await ClockCycles(dut.clk, BIT)


async def uart_recv(dut, timeout=200000):
    n = 0
    while int(dut.uart_tx.value) == 1:
        await ClockCycles(dut.clk, 1)
        n += 1
        assert n < timeout, "UART reply timed out"
    await ClockCycles(dut.clk, BIT + BIT // 2)
    b = 0
    for i in range(8):
        b |= int(dut.uart_tx.value) << i
        await ClockCycles(dut.clk, BIT)
    assert int(dut.uart_tx.value) == 1, "UART stop bit"
    return b


async def setup(dut):
    cocotb.start_soon(Clock(dut.clk, 83334, unit="ps").start())   # ~12 MHz
    dut.ena.value = 1
    dut.scl.value = 1
    dut.master_low.value = 0
    dut.selftest.value = 0
    dut.uart_rx.value = 1
    dut.rst_n.value = 0
    await ClockCycles(dut.clk, 10)
    dut.rst_n.value = 1
    await ClockCycles(dut.clk, 10)


@cocotb.test()
async def test_cyd_i2c_protocol(dut):
    """Probe, configure, program, read back, increment/decrement (board.h)."""
    await setup(dut)
    b = I2C(dut)
    assert int(dut.uo_out.value) & 1 == 1, "MATCH_N high after reset"
    assert int(dut.uio_oe.value) == 0

    for addr in (0x20, 0x2C, 0x2D, 0x2E):          # board::detect()
        await b.write(addr, [])
    await b.start()                                  # not on the board
    await b.put(0x21 << 1, ack=False)
    await b.stop()

    await b.write(0x20, [0x00, 0x00, 0xFE])         # board::configure()
    await b.write(0x20, [0x14, 0x00, 0x00])
    assert (int(dut.uo_out.value) >> 2) & 1 == 1, "CONFIGURED"

    for codes in ([128] * 12, [256] * 12, [0] * 12, DIGIT0):
        await b.program(codes)                       # board::programRaw()
        for chip in range(3):
            for ch in range(4):
                got = await b.read_pot(chip, ch)     # board::readWiper()
                assert got == codes[chip * 4 + ch], (chip, ch, got)

    # MCP4461 increment x2, decrement x1 on 0x2C channel 0 (from 96)
    if HAS_INCDEC:
        await b.write(0x2C, [0x04, 0x04, 0x08])
        assert await b.read_pot(0, 0) == 97


@cocotb.test()
async def test_neuron_over_i2c(dut):
    """MATCH_N for each frame equals z > 0 (relay board model, ideal pots)."""
    await setup(dut)
    b = I2C(dut)
    await b.write(0x20, [0x00, 0x00, 0xFE])
    rng = random.Random(26)
    programs = [DIGIT0, [rng.randrange(257) for _ in range(12)]]
    for codes in programs:
        await b.program(codes)
        frames = [0, 511, 0b111101111, 0b010010010] + \
            [rng.randrange(512) for _ in range(12)]
        for p in frames:
            await b.write(0x20, [0x12, p & 0xFF, p >> 8])   # board::present()
            await ClockCycles(dut.clk, 30)
            want = node(p, codes) > 0
            uo = int(dut.uo_out.value)
            assert uo & 1 == (0 if want else 1), (codes, p, node(p, codes))
            assert (uo >> 1) & 1 == int(want)
            assert (uo >> 6) & 1 == int(node(p, codes) < 0), "Z_NEG"


@cocotb.test(skip=not HAS_UART)
async def test_uart_fpga_protocol(dut):
    """fpga/ protocol: AA lo hi -> 55 match z0 z1 z2 xor."""
    await setup(dut)
    b = I2C(dut)
    await b.program(DIGIT0)
    for p in (0b111101111, 0b010010010, 0b111111111):
        sender = cocotb.start_soon(_send_frame(dut, p))
        reply = [await uart_recv(dut) for _ in range(6)]
        await sender
        z = node(p, DIGIT0)
        z24 = z & 0xFFFFFF
        want = [0x55, int(z > 0), z24 & 0xFF, (z24 >> 8) & 0xFF, z24 >> 16]
        want.append(want[1] ^ want[2] ^ want[3] ^ want[4])
        assert reply == want, (p, [hex(x) for x in reply], z)


async def _send_frame(dut, p):
    for byte in (0xAA, p & 0xFF, p >> 8):
        await uart_send(dut, byte)


@cocotb.test(skip=not HAS_SELF)
async def test_selftest_and_reset(dut):
    """SELFTEST pin shows digit 0 on the ring (match); reset clears all."""
    await setup(dut)
    dut.selftest.value = 1
    await ClockCycles(dut.clk, 3 * 32768)
    dut.selftest.value = 0
    await ClockCycles(dut.clk, 2 * 32768)
    uo = int(dut.uo_out.value)
    assert (uo >> 3) & 1 == 1, "SELFTEST_ON"
    assert uo & 1 == 0, "ring '0' should match (z = +104)"
    b = I2C(dut)
    await b.write(0x20, [0x12, 0x00, 0x00])          # host takes over
    assert (int(dut.uo_out.value) >> 3) & 1 == 0
    dut.rst_n.value = 0
    await ClockCycles(dut.clk, 4)
    assert int(dut.uo_out.value) & 1 == 1
    assert int(dut.uio_oe.value) == 0
