#!/usr/bin/env python3
"""
Apply exact TFA9890 register init from Samsung SM-T385's Tfa9890.cnt
(profile: left + Bypass, or --restore) over /dev/i2c-8 (0x34).
"""
import fcntl
import struct
import sys

I2C_RDWR = 0x0707
I2C_M_RD = 0x0001
ADDR = 0x34
DEV = "/dev/i2c-8"

# Minimal ctypes wrapper for Linux I2C_RDWR (big-endian 16-bit registers)
import ctypes

class i2c_msg(ctypes.Structure):
    _fields_ = [
        ("addr", ctypes.c_uint16),
        ("flags", ctypes.c_uint16),
        ("len", ctypes.c_uint16),
        ("buf", ctypes.c_void_p),
    ]

class i2c_rdwr_ioctl_data(ctypes.Structure):
    _fields_ = [
        ("msgs", ctypes.POINTER(i2c_msg)),
        ("nmsgs", ctypes.c_uint32),
    ]

def read_reg(fd, reg):
    wbuf = ctypes.create_string_buffer(bytes([reg]), 1)
    rbuf = ctypes.create_string_buffer(2)
    msgs = (i2c_msg * 2)()
    msgs[0].addr, msgs[0].flags, msgs[0].len, msgs[0].buf = ADDR, 0, 1, ctypes.addressof(wbuf)
    msgs[1].addr, msgs[1].flags, msgs[1].len, msgs[1].buf = ADDR, I2C_M_RD, 2, ctypes.addressof(rbuf)
    data = i2c_rdwr_ioctl_data(msgs, 2)
    fcntl.ioctl(fd, I2C_RDWR, data)
    b = rbuf.raw
    return (b[0] << 8) | b[1]

def write_reg(fd, reg, val):
    wbuf = ctypes.create_string_buffer(bytes([reg, (val >> 8) & 0xff, val & 0xff]), 3)
    msgs = (i2c_msg * 1)()
    msgs[0].addr, msgs[0].flags, msgs[0].len, msgs[0].buf = ADDR, 0, 3, ctypes.addressof(wbuf)
    data = i2c_rdwr_ioctl_data(msgs, 1)
    fcntl.ioctl(fd, I2C_RDWR, data)

def write_bf(fd, field, value):
    reg = (field >> 8) & 0xff
    pos = (field >> 4) & 0xf
    length = (field & 0xf) + 1
    mask = ((1 << length) - 1) << pos
    old = read_reg(fd, reg)
    new = (old & ~mask) | ((value << pos) & mask)
    write_reg(fd, reg, new)
    print(f"  reg 0x{reg:02x} [pos={pos} len={length}] 0x{old:04x} -> 0x{new:04x} (val={value})")

# Decoded directly from Samsung Tfa9890.cnt
DEV_LEFT_INIT = [
    (0x04c3, 0x0008),  # I2SSR = 48 kHz
    (0x0732, 0x0004),
    (0x0970, 0x0000),
    (0x0702, 0x0007),
    (0x09e0, 0x0000),
    (0x0800, 0x0001),
    (0x0818, 0x0019),
    (0x400f, 0x5a6b),  # unlock hidden regs
    (0x6007, 0x005a),  # hidden reg 0x60
    (0x5007, 0x00fd),  # hidden reg 0x50
    (0x400f, 0x0000),  # lock hidden regs
    (0x0a02, 0x0002),
    (0x04b0, 0x0001),
]

PROFILE_BYPASS = [
    (0x4900, 0x0001),
    (0x0431, 0x0001),
    (0x0920, 0x0000),  # CFE = 0 (Bypass DSP)
    (0x0461, 0x0000),  # CHSA = Left
]

def main():
    with open(DEV, "r+b", buffering=0) as f:
        fd = f.fileno()
        print("Before: STATUS=0x%04x CTRL=0x%04x I2S=0x%04x 0x0a=0x%04x" % (
            read_reg(fd, 0x00), read_reg(fd, 0x09), read_reg(fd, 0x04), read_reg(fd, 0x0a)
        ))
        print("Applying Tfa9890.cnt [left] init:")
        for field, val in DEV_LEFT_INIT:
            write_bf(fd, field, val)
        print("Applying Tfa9890.cnt [Bypass] profile:")
        for field, val in PROFILE_BYPASS:
            write_bf(fd, field, val)
        # Ensure powered on and amplifier enabled
        write_bf(fd, 0x0900, 0)  # PWDN = 0
        write_bf(fd, 0x0930, 1)  # AMPE = 1
        print("After:  STATUS=0x%04x CTRL=0x%04x I2S=0x%04x 0x0a=0x%04x" % (
            read_reg(fd, 0x00), read_reg(fd, 0x09), read_reg(fd, 0x04), read_reg(fd, 0x0a)
        ))

if __name__ == "__main__":
    main()
