#!/usr/bin/env python3
"""Decode soundd2low.SDT's compressed entries: a plain-Python port of the
engine's own low-quality sound codec (D3DPopTB.exe 0x00577960 family).

    python3 tools/sdt_lowcodec.py [game-dir] [index ...]   # dump a few entries

The low-quality effect bank's flag-0x10 entries are a Bullfrog LPC codec:
12 reflection coefficients per 432-sample frame (interpolated over four
steps), four 108-sample subframes of pitch prediction plus a coded residual,
and a 12th-order all-pole synthesis filter. The full decode, with addresses,
is docs/formats/sdt-lowcodec.md. This module reproduces the exe's arithmetic
operation for operation:

  * every x87 operation is an IEEE double operation here, because the game
    runs the FPU at 53-bit precision (CRT control word 0x27f; Unicorn honours
    it too), and every `fstp dword` is a round to float32 (`_F[0] = x`);
  * sums are accumulated in exactly the exe's order (the synthesis filter's
    12 products are added in the unrolled order 9,5,1,10,6,2,11,7,3,8,4,0 of
    its history slots, not 0..11). Measured, that order changes no byte of
    the shipped data (double has ~29 bits of headroom over the float32 each
    sum is rounded to), but float addition is not associative, so it is kept;
  * the float -> int16 step is `fistp` (round half to even), `& 0x1ffff`,
    then 0x00577af0's clamp — including its wrap for values >= 0x10000.

tools/sdt_lowcodec_oracle.py still RUNS the exe's routines in Unicorn, and
tools/test_sdt_lowcodec.py holds this port to it byte for byte. Standard
library only (the frozen player converter bundles neither numpy nor Unicorn).
"""
import array
import os
import struct
import sys

HERE = os.path.dirname(os.path.abspath(__file__))

FRAME = 432                    # samples per channel per decoded frame
SUBFRAME = 108                 # 4 subframes per frame
ORDER = 12                     # LPC order

FLAG_STEREO = 0x01
FLAG_NO_CHANNEL_BIT = 0x04
FLAG_LOWCODEC = 0x10
FLAG_REST = 0x80

# Tables copied verbatim from D3DPopTB.exe (test_sdt_lowcodec.py compares them
# with the exe's bytes when the game is present).
Q6_HEX = (  # 0x005eb5e8, 256 bytes
    "00000000b62c7fbf12867dbf7fdf7bbfeb387abf479278bfb3eb76bf0f4575bf"
    "7c9e73bfe5456ebf75ab67bf171161bfa7765abf38dc53bfd9414dbf69a746bf"
    "fa0c40bf9b7239bf2cd832bfbcae2bbfee791ebf0f4511bf411004bfe5b6edbe"
    "274dd3be8ae3b8beee799ebe521084be274d53beee791ebe6a4dd3bde44c53bd"
    "00000000e44c533d6a4dd33dee791e3e274d533e5210843eee799e3e8ae3b83e"
    "274dd33ee5b6ed3e4110043f0f45113fee791e3fbcae2b3f2cd8323f9b72393f"
    "fa0c403f69a7463fd9414d3f38dc533fa7765a3f1711613f75ab673fe5456e3f"
    "7c9e733f0f45753fb3eb763f4792783feb387a3f7fdf7b3f12867d3fb62c7f3f"
)
Q5_HEX = (  # 0x005eb628, 128 bytes
    "fa0c40bf9b7239bf2cd832bfbcae2bbfee791ebf0f4511bf411004bfe5b6edbe"
    "274dd3be8ae3b8beee799ebe521084be274d53beee791ebe6a4dd3bde44c53bd"
    "00000000e44c533d6a4dd33dee791e3e274d533e5210843eee799e3e8ae3b83e"
    "274dd33ee5b6ed3e4110043f0f45113fee791e3fbcae2b3f2cd8323f9b72393f"
)
LUT_HEX = (  # 0x005eb6e8, 512 bytes
    "040605090406050d0406050a04060511040605090406050e0406050a04060515"
    "040605090406050d0406050a04060512040605090406050e0406050a04060519"
    "040605090406050d0406050a04060511040605090406050e0406050a04060516"
    "040605090406050d0406050a04060512040605090406050e0406050a04060500"
    "040605090406050d0406050a04060511040605090406050e0406050a04060515"
    "040605090406050d0406050a04060512040605090406050e0406050a0406051a"
    "040605090406050d0406050a04060511040605090406050e0406050a04060516"
    "040605090406050d0406050a04060512040605090406050e0406050a04060502"
    "040b070f040c0813040b0710040c0817040b070f040c0814040b0710040c081b"
    "040b070f040c0813040b0710040c0818040b070f040c0814040b0710040c0801"
    "040b070f040c0813040b0710040c0817040b070f040c0814040b0710040c081c"
    "040b070f040c0813040b0710040c0818040b070f040c0814040b0710040c0803"
    "040b070f040c0813040b0710040c0817040b070f040c0814040b0710040c081b"
    "040b070f040c0813040b0710040c0818040b070f040c0814040b0710040c0801"
    "040b070f040c0813040b0710040c0817040b070f040c0814040b0710040c081c"
    "040b070f040c0813040b0710040c0818040b070f040c0814040b0710040c0803"
)
REC_HEX = (  # 0x005eb8e8, 348 bytes
    "0100000008000000000000000100000007000000000000000000000008000000"
    "0000000000000000070000000000000000000000020000000000000000000000"
    "02000000000080bf00000000020000000000803f0000000003000000000080bf"
    "00000000030000000000803f0100000004000000000000c00100000004000000"
    "000000400100000003000000000000c001000000030000000000004001000000"
    "05000000000040c00100000005000000000040400100000004000000000040c0"
    "0100000004000000000040400100000006000000000080c00100000006000000"
    "000080400100000005000000000080c001000000050000000000804001000000"
    "070000000000a0c001000000070000000000a04001000000060000000000a0c0"
    "01000000060000000000a04001000000080000000000c0c00100000008000000"
    "0000c04001000000070000000000c0c001000000070000000000c040"
)
CONST_HEX = (  # 0x00594d20, 36 bytes
    "000000416f12833ab81e853f0000803e8988883d45b9933c49ee183ffbaeea3d"
    "0000003f"
)
Q6 = struct.unpack("<64f", bytes.fromhex("".join(Q6_HEX)))    # 6-bit reflection coefficient levels
Q5 = struct.unpack("<32f", bytes.fromhex("".join(Q5_HEX)))    # 5-bit levels
_lut = bytes.fromhex("".join(LUT_HEX))
LUT = (_lut[:256], _lut[256:])                                  # residual code: next 8 bits -> record
REC = [struct.unpack_from("<IIf", bytes.fromhex("".join(REC_HEX)), 12 * i)
       for i in range(29)]                                      # (next row, bits used, value)
(C_GAIN_STEP, C_RATIO_STEP, C_RATIO_BASE, C_QUARTER, C_FIFTEENTH,
 C_INTERP5, C_INTERP1, C_INTERP3, C_HALF) = struct.unpack(
    "<9f", bytes.fromhex("".join(CONST_HEX)))

# The synthesis filter's unrolled accumulation order (0x005790d3): sample s of
# a 12-sample block multiplies history slot j by coefficient (j + s) % 12,
# adding the slots in this order, and stores itself in slot 11 - s.
SYNTH_SLOTS = (9, 5, 1, 10, 6, 2, 11, 7, 3, 8, 4, 0)

# Offsets (in dwords) inside one channel's 0xd34-byte state (0x00578ab0).
M_GAIN = 1            # +0x004: 64 excitation gains, geometric
M_K = 65              # +0x104: 12 reflection coefficients (carried between frames)
M_HIST = 77           # +0x134: 12 synthesis-filter history slots
M_EXC = 89            # +0x164: 324 samples of excitation history ...
M_OUT = 413           # +0x674: ... followed by the frame's 432 samples
M_SIZE = 845          # 0x34d dwords

_F = array.array("f", [0.0])


def f32(x):
    """`fstp dword`: round a double to float32 (overflow -> inf, as the x87
    does with exceptions masked)."""
    _F[0] = x
    return _F[0]


class _Bits:
    """The bit reader 0x00578790 (read) / 0x00578860 (skip): LSB first, a
    32-bit buffer topped up by ONE byte whenever fewer than 8 bits remain.
    Bytes past the payload read as zero. They can never reach emitted output:
    a frame is only emitted while the read pointer is still short of the end,
    i.e. when every byte it loaded lay inside the payload. The pad only has to
    outlast one frame of both channels (zeros end every escape at once, so a
    channel's frame is under 800 bytes)."""
    __slots__ = ("data", "ptr", "buf", "cnt")

    def __init__(self, payload):
        self.data = payload + b"\0" * 4096
        self.buf = self.data[0]                  # 0x00578b23
        self.ptr = 1
        self.cnt = 8

    def read(self, n):
        v = self.buf & ((1 << n) - 1)            # mask table 0x5eb5c0
        self.buf >>= n
        self.cnt -= n
        if self.cnt < 8:
            self.buf |= self.data[self.ptr] << self.cnt
            self.ptr += 1
            self.cnt += 8
        return v

    def skip(self, n):
        self.buf >>= n
        self.cnt -= n
        if self.cnt < 8:
            self.buf |= self.data[self.ptr] << self.cnt
            self.ptr += 1
            self.cnt += 8


def _new_channel(nb, g0, ratio):
    """0x00578ab0: the per-channel state, as a flat list of floats indexed by
    dword offset (so a pitch lag reaching below the excitation history reads
    whatever the exe would read there)."""
    m = [0.0] * M_SIZE
    m[0] = nb
    m[M_GAIN] = g0
    for i in range(1, 64):
        m[M_GAIN + i] = f32(m[M_GAIN + i - 1] * ratio)
    return m


def _residual(bits, mode, out, base, stride):
    """0x00578900: 108/stride residual values into out[base + k*stride]."""
    pos = 0
    if mode == 0:
        # Two-bit ternary code: x0 -> 0 (1 bit), 01 -> -2, 11 -> +2.
        while pos < SUBFRAME:
            c = bits.buf & 3
            if c & 1:
                out[base + pos] = -2.0 if c == 1 else 2.0
                bits.skip(2)
            else:
                out[base + pos] = 0.0
                bits.skip(1)
            pos += stride
        return
    row = 0
    while pos < SUBFRAME:
        e = LUT[row][bits.buf & 0xFF]
        row, used, val = REC[e]
        bits.skip(used)
        if e > 3:                                # a literal -6..+6
            out[base + pos] = val
            pos += stride
        elif e > 1:                              # a run of zeros, 7..70
            n = bits.read(6) + 7
            if stride * n + pos > SUBFRAME:
                n = (SUBFRAME - pos) // stride   # idiv, both positive
            for _ in range(n):
                out[base + pos] = 0.0
                pos += stride
        else:                                    # escape: |v| >= 7, unary
            mag = 7
            while bits.read(1) == 1:
                mag += 1
            out[base + pos] = float(mag if bits.read(1) == 1 else -mag)
            pos += stride


def _direct_form(k):
    """0x00579820: the 12 reflection coefficients -> 12 direct-form
    predictor coefficients, in the exe's own (lattice-impulse) formulation."""
    s = [1.0] + list(k[:11])                     # [esp+0x14] = 1.0, then k[0..10]
    h = []
    a = [0.0] * ORDER
    for i in range(ORDER):
        x = -(k[11] * s[11])                     # fld k[11]; fmul; fchs
        for j in range(10, -1, -1):
            x = x - k[j] * s[j]                  # fsubr st(1)
            s[j + 1] = f32(s[j] + x * k[j])
        x = f32(x)
        s[0] = x
        h.append(x)
        acc = x
        for t in range(i):
            acc = acc - h[i - 1 - t] * a[t]      # fsubp st(1)
        a[i] = f32(acc) if i else x
    return a


def _synthesise(m, start, blocks):
    """0x005790a0: the all-pole filter, in place over m[M_OUT + start ...],
    `blocks` blocks of 12 samples, with the CURRENT coefficients m[M_K..]."""
    a = _direct_form(m[M_K:M_K + ORDER])
    rot = [[a[(j + s) % 12] for j in SYNTH_SLOTS] for s in range(12)]
    h = m[M_HIST:M_HIST + 12]
    p = M_OUT + start
    for _ in range(blocks):
        for s in range(12):
            c = rot[s]
            acc = (h[9] * c[0] + h[5] * c[1] + h[1] * c[2] + h[10] * c[3]
                   + h[6] * c[4] + h[2] * c[5] + h[11] * c[6] + h[7] * c[7]
                   + h[3] * c[8] + h[8] * c[9] + h[4] * c[10] + h[0] * c[11])
            _F[0] = acc + m[p]
            v = _F[0]
            h[11 - s] = v
            m[p] = v
            p += 1
    m[M_HIST:M_HIST + 12] = h


def _decode_frame(bits, m, hdr_bit):
    """0x00578d00: one channel's 432 samples into m[M_OUT ...]."""
    nb = m[0]
    first = bits.read(6)
    mode = 1 if first < nb else 0                # cmp / adc at 0x578d26
    d = [0.0] * ORDER
    d[0] = f32((Q6[first] - m[M_K]) * C_QUARTER)
    for j in range(1, 4):
        d[j] = f32((Q6[bits.read(6)] - m[M_K + j]) * C_QUARTER)
    for j in range(4, 12):
        d[j] = f32((Q5[bits.read(5)] - m[M_K + j]) * C_QUARTER)
    buf = [0.0] * (SUBFRAME + 10)                # 5 zero guards each side
    for sub in range(4):
        pos = 216 + SUBFRAME * sub               # ebp: 216, 324, 432, 540
        src = M_EXC + pos - bits.read(8)
        beta = f32(bits.read(4) * C_FIFTEENTH)
        gain = m[M_GAIN + bits.read(6)]
        if hdr_bit == 0:
            _residual(bits, mode, buf, 5, 1)
        else:
            phase = bits.read(1)
            zero_other = bits.read(1)
            _residual(bits, mode, buf, 5 + phase, 2)
            if zero_other:
                for t in range(6 - phase, 5 + SUBFRAME, 2):
                    buf[t] = 0.0
            else:
                for i in (0, 1, 2, 3, 4, SUBFRAME + 5, SUBFRAME + 6,
                          SUBFRAME + 7, SUBFRAME + 8, SUBFRAME + 9):
                    buf[i] = 0.0
                for t in range(6 - phase, 5 + SUBFRAME, 2):
                    buf[t] = f32((buf[t + 5] + buf[t - 5]) * C_INTERP5
                                 + (buf[t + 1] + buf[t - 1]) * C_INTERP1
                                 - (buf[t + 3] + buf[t - 3]) * C_INTERP3)
                gain = f32(gain * C_HALF)
        dst = M_OUT + pos - 216
        for n in range(SUBFRAME):
            _F[0] = m[src + n] * beta + buf[5 + n] * gain
            m[dst + n] = _F[0]
    # 0x578f9a: keep the last 324 excitation samples as history.
    m[M_EXC:M_EXC + 324] = m[M_EXC + 432:M_EXC + 756]
    # 0x578fbb..0x57908b: step the coefficients toward the new frame's in
    # four increments, filtering 12, 12, 12 then 396 samples.
    for start, blocks in ((0, 1), (12, 1), (24, 1), (36, 33)):
        for j in range(ORDER):
            m[M_K + j] = f32(m[M_K + j] + d[j])
        _synthesise(m, start, blocks)


def _to_int16(v):
    """`fistp` (round half even; indefinite 0x80000000 out of range), then
    `& 0x1ffff` and 0x00577af0's clamp, stored as a word."""
    if v != v or not (-2147483648.5 < v < 2147483647.5):
        n = 0x80000000
    else:
        n = round(v)
    n &= 0x1FFFF
    if 0x7FFF < n < 0x18000:
        n = 0x7FFF if n < 0x10000 else 0x8000
    return n & 0xFFFF


def decode(e):
    """An entry from read_entries() -> (pcm bytes, little-endian int16,
    channels interleaved; channels). Mirrors open 0x00577aa0 and FILL
    0x00577b20 as the stream object 0x00577960 sets them up."""
    size = e["size"]
    flags = e["flags"]
    ch = 2 if flags & FLAG_STEREO else 1
    payload = e["raw"][0x28:0x28 + size]
    bits = _Bits(payload)
    # Frame header 0x00578b10.
    stereo = bits.read(1) if not (flags & FLAG_NO_CHANNEL_BIT) else 0
    hdr_bit = bits.read(1)
    nb = 0x20 - bits.read(4)
    g0 = f32((bits.read(4) + 1) * C_GAIN_STEP)
    ratio = f32(bits.read(6) * C_RATIO_STEP + C_RATIO_BASE)
    chans = [_new_channel(nb, g0, ratio)]
    chans.append(_new_channel(nb, g0, ratio) if stereo else [0.0] * M_SIZE)
    out = array.array("H")
    while True:
        # 0x005798e0, then vtable +0x64 (0x00577bf0): a frame decoded once the
        # read pointer has reached the payload end is never emitted.
        _decode_frame(bits, chans[0], hdr_bit)
        if stereo:
            _decode_frame(bits, chans[1], hdr_bit)
        if bits.ptr >= size:
            break
        if ch == 1:
            out.extend(_to_int16(v) for v in chans[0][M_OUT:M_OUT + FRAME])
        else:
            l = chans[0][M_OUT:M_OUT + FRAME]
            r = chans[1][M_OUT:M_OUT + FRAME]
            for i in range(FRAME):
                out.append(_to_int16(l[i]))
                out.append(_to_int16(r[i]))
    if sys.byteorder != "little":
        out.byteswap()
    return out.tobytes(), ch


def read_entries(path):
    """Every entry of an SDT by ENGINE index (0-based here; the engine's
    sample indices are 1-based). Unlike popdata.SoundBank this keeps the
    zero-length entries, because the low bank has 39 of them and dropping
    them would shift every index after the first."""
    d = open(path, "rb").read()
    n = struct.unpack_from("<I", d, 0)[0]
    out = []
    for i in range(n):
        off = struct.unpack_from("<I", d, 4 + 4 * i)[0]
        hs, size = struct.unpack_from("<II", d, off)
        rate, bits, flags = struct.unpack_from("<HBB", d, off + 0x18)
        loop_start, loop_end = struct.unpack_from("<II", d, off + 0x20)
        out.append({
            "index": i,
            "name": d[off + 8:off + 24].split(b"\0")[0].decode("latin1", "replace"),
            "size": size, "rate": rate, "bits": bits, "flags": flags,
            "loop_start": loop_start, "loop_end": loop_end,
            "raw": d[off:off + hs + size],
            "hdr_size": hs,
        })
    return out


def lag1(pcm, ch):
    a = array.array("h")
    a.frombytes(pcm)
    x = [sum(a[i:i + ch]) / ch for i in range(0, len(a) - ch + 1, ch)]
    if len(x) < 3:
        return 0.0
    m = sum(x) / len(x)
    num = sum((x[i] - m) * (x[i + 1] - m) for i in range(len(x) - 1))
    den = sum((v - m) ** 2 for v in x)
    return num / den if den else 0.0


def main():
    game = sys.argv[1] if len(sys.argv) > 1 else os.path.join(HERE, "..", "oldgamefiles", "extracted")
    ents = read_entries(os.path.join(game, "Sound", "soundd2low.SDT"))
    for i in [int(a) for a in sys.argv[2:]] or [1, 2, 84, 392]:
        e = ents[i]
        if not (e["flags"] & FLAG_LOWCODEC) or not e["size"]:
            print("%3d %-14s flags 0x%02x: not a codec entry" % (i, e["name"], e["flags"]))
            continue
        pcm, ch = decode(e)
        frames = len(pcm) // (2 * ch)
        print("%3d %-14s %5d Hz ch %d  %6d frames = %.3f s  lag1 %.3f" % (
            i, e["name"], e["rate"], ch, frames, frames / e["rate"], lag1(pcm, ch)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
