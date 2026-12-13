#!/usr/bin/env python3
"""
Full NXP CoolFlux DSP uploader for Samsung SM-T385 TFA9890 (Tfa9890.cnt):
  1. [left] device register init (including hidden 0x50/0x60)
  2. PA1_00 DSP firmware patch (22 raw I2C packets)
  3. CO1_01 config (0x01, 0x0e, 165B = 55 words)
  4. SP1_00 speaker model (0x01, 0x06, 423B = 141 words)
  5. VP2_01 preset (0x01, 0x0d, 252B)
  6. [HQ] profile + SBSL=1 (0x09=0x822c -> STATUS=0xd05f!)
Usage: sudo python3 tfa9890_dsp_boot.py /lib/firmware/Tfa9890.cnt
"""
import ctypes
import fcntl
import struct
import sys
import time

I2C_RDWR = 0x0707
I2C_M_RD = 0x0001
ADDR = 0x34
DEV = "/dev/i2c-8"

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

def i2c_write_raw(fd, payload: bytes):
    wbuf = ctypes.create_string_buffer(payload, len(payload))
    msgs = (i2c_msg * 1)()
    msgs[0].addr, msgs[0].flags, msgs[0].len, msgs[0].buf = ADDR, 0, len(payload), ctypes.addressof(wbuf)
    fcntl.ioctl(fd, I2C_RDWR, i2c_rdwr_ioctl_data(msgs, 1))

def read_reg(fd, reg):
    wbuf = ctypes.create_string_buffer(bytes([reg]), 1)
    rbuf = ctypes.create_string_buffer(2)
    msgs = (i2c_msg * 2)()
    msgs[0].addr, msgs[0].flags, msgs[0].len, msgs[0].buf = ADDR, 0, 1, ctypes.addressof(wbuf)
    msgs[1].addr, msgs[1].flags, msgs[1].len, msgs[1].buf = ADDR, I2C_M_RD, 2, ctypes.addressof(rbuf)
    fcntl.ioctl(fd, I2C_RDWR, i2c_rdwr_ioctl_data(msgs, 2))
    b = rbuf.raw
    return (b[0] << 8) | b[1]

def write_reg(fd, reg, val):
    i2c_write_raw(fd, bytes([reg, (val >> 8) & 0xff, val & 0xff]))

def write_bf(fd, field, value):
    reg = (field >> 8) & 0xff
    pos = (field >> 4) & 0xf
    length = (field & 0xf) + 1
    mask = ((1 << length) - 1) << pos
    old = read_reg(fd, reg)
    new = (old & ~mask) | ((value << pos) & mask)
    write_reg(fd, reg, new)

def wait_dsp_ack(fd, timeout=0.5):
    t0 = time.time()
    while time.time() - t0 < timeout:
        st = read_reg(fd, 0x73)
        if st & 0x0100:
            return st
        time.sleep(0.005)
    return read_reg(fd, 0x73)

def dsp_write_dmem(fd, start_addr, payload: bytes):
    write_reg(fd, 0x70, 0x0002)
    write_reg(fd, 0x71, start_addr)
    chunk = 120
    for off in range(0, len(payload), chunk):
        i2c_write_raw(fd, bytes([0x72]) + payload[off : off + chunk])

def dsp_rpc_write(fd, module_id, param_id, payload: bytes, name=""):
    msg = bytes([0x00, 0x80 | (module_id & 0x7f), param_id & 0xff]) + payload
    rem = len(msg) % 3
    if rem:
        msg += b"\x00" * (3 - rem)
    dsp_write_dmem(fd, 0x0001, msg)
    write_reg(fd, 0x70, 0x0112)
    st = wait_dsp_ack(fd)
    write_reg(fd, 0x70, 0x0002)
    write_reg(fd, 0x71, 0x0000)
    rbuf = ctypes.create_string_buffer(3)
    wbuf = ctypes.create_string_buffer(bytes([0x72]), 1)
    msgs = (i2c_msg * 2)()
    msgs[0].addr, msgs[0].flags, msgs[0].len, msgs[0].buf = ADDR, 0, 1, ctypes.addressof(wbuf)
    msgs[1].addr, msgs[1].flags, msgs[1].len, msgs[1].buf = ADDR, I2C_M_RD, 3, ctypes.addressof(rbuf)
    fcntl.ioctl(fd, I2C_RDWR, i2c_rdwr_ioctl_data(msgs, 2))
    print(f"  RPC {name} (len={len(payload)}): CF_STATUS=0x{st:04x} reply={rbuf.raw.hex()}")
    return rbuf.raw

DEV_LEFT_INIT = [
    (0x04c3, 0x0008),
    (0x0732, 0x0004),
    (0x0970, 0x0000),
    (0x0702, 0x0007),
    (0x09e0, 0x0000),
    (0x0800, 0x0001),
    (0x0818, 0x0019),
    (0x400f, 0x5a6b),
    (0x6007, 0x005a),
    (0x5007, 0x00fd),
    (0x400f, 0x0000),
    (0x0a02, 0x0002),
    (0x04b0, 0x0001),
]

PROFILE_HQ = [
    (0x4900, 0x0001),
    (0x04c3, 0x0008),
    (0x0461, 0x0002),
    (0x0431, 0x0003),
    (0x0920, 0x0001),
    (0x05f0, 0x0000),
    (0x0523, 0x0004),
    (0x0670, 0x0000),
]

def main():
    cnt_path = sys.argv[1] if len(sys.argv) > 1 else "/lib/firmware/Tfa9890.cnt"
    cnt = open(cnt_path, "rb").read()
    pa = cnt[0x0127 : 0x0127 + 0x090a]
    co = cnt[0x0a52 : 0x0a52 + 0x00c9]
    sp = cnt[0x0b52 : 0x0b52 + 0x01f0]
    vp = cnt[0x0d8b : 0x0d8b + 0x035c]
    assert pa[:6] == b"PA1_00"
    assert co[:6] == b"CO1_01"
    assert sp[:6] == b"SP1_00"

    pkts = []
    idx = 0x2a
    while idx < len(pa):
        length = struct.unpack_from("<H", pa, idx)[0]
        idx += 2
        if length == 0 or idx + length > len(pa):
            break
        pkts.append(pa[idx : idx + length])
        idx += length

    co_payload = co[36:]
    sp_payload = sp[73:]

    with open(DEV, "r+b", buffering=0) as f:
        fd = f.fileno()
        print("BEFORE: STATUS=0x%04x 0x04=0x%04x 0x05=0x%04x 0x06=0x%04x 0x09=0x%04x 0x0a=0x%04x" % (
            read_reg(fd, 0x00), read_reg(fd, 0x04), read_reg(fd, 0x05),
            read_reg(fd, 0x06), read_reg(fd, 0x09), read_reg(fd, 0x0a),
        ))

        for field, val in DEV_LEFT_INIT:
            write_bf(fd, field, val)

        write_bf(fd, 0x0900, 0)
        write_bf(fd, 0x0920, 1)
        write_bf(fd, 0x0930, 0)
        time.sleep(0.02)

        for pkt in pkts:
            i2c_write_raw(fd, pkt)
        print(f"Uploaded PA1_00 ({len(pkts)} packets)")

        write_reg(fd, 0x0a, 0x3ec2)
        for field, val in PROFILE_HQ:
            write_bf(fd, field, val)
        time.sleep(0.05)

        dsp_rpc_write(fd, 1, 0x0e, co_payload, "CO1_01 (0x01, 0x0e)")
        dsp_rpc_write(fd, 1, 0x06, sp_payload, "SP1_00 (0x01, 0x06)")
        if vp[:6] == b"VP2_01":
            dsp_rpc_write(fd, 1, 0x0d, vp[36 : 36 + 252], "VP2_01 (0x01, 0x0d)")

        write_reg(fd, 0x06, 0x0000)
        write_reg(fd, 0x09, 0x822c)
        time.sleep(0.05)

        print("AFTER:  STATUS=0x%04x CF_STATUS=0x%04x 0x04=0x%04x 0x05=0x%04x 0x06=0x%04x 0x09=0x%04x 0x0a=0x%04x" % (
            read_reg(fd, 0x00), read_reg(fd, 0x73), read_reg(fd, 0x04),
            read_reg(fd, 0x05), read_reg(fd, 0x06), read_reg(fd, 0x09), read_reg(fd, 0x0a),
        ))

if __name__ == "__main__":
    main()
