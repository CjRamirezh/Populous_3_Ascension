#!/usr/bin/env python3
"""The ORACLE for the low-quality sound codec: RUN D3DPopTB.exe's own decoder.

    python3 tools/sdt_lowcodec_oracle.py [game-dir] [index ...]   # run + compare

The converter decodes soundd2low.SDT with tools/sdt_lowcodec.py, a plain
Python port of the codec (docs/formats/sdt-lowcodec.md). This module is what
that port is held to: it executes the exe's own open and fill routines in
Unicorn through tools/x86_oracle.py, exactly as the stream factory 0x00570590
sets them up, so its output is the engine's, sample for sample, including the
float->int16 conversion. tools/test_sdt_lowcodec.py compares the two byte for
byte. Unicorn is a development dependency only: nothing in the player
converter imports this file.

The pieces, all D3DPopTB.exe (DECODED 2026-10-21):
  0x00577960  ctor of the decoder STREAM (vtable 0x5949a0, 0x5c bytes):
              +0x34 payload start (entry + 0x28), +0x58 payload end
              (+0x34 + entry[+4]), +0x54 channels = (flags & 1) ? 2 : 1,
              +0x50 the 0x1a7c-byte codec state, +0x44 an 8-byte bit-reader
              object (vtable 0x594a08: [0] 0x578860, [4] 0x578790 = read n
              bits LSB-first through the mask table 0x5eb5c0), +0x4c bit 0 =
              entry flag 0x04 ("no channel bit in the frame header").
              We reproduce these stores by hand: the ctor itself installs an
              SEH frame (fs:[0]) and mallocs, neither of which the oracle has.
  0x00577aa0  open: frame-header parse 0x00578b10, then +0x48 = 0x1b0 (432).
  0x00577b20  FILL(out, nbytes, &written) — the routine QMixer's stream pump
              calls. Per output frame: when +0x48 reaches 432 it decodes the
              next frame (0x005798e0), zeroes +0x48 and asks vtable[+0x64]
              (0x00577bf0: read pointer >= payload end) whether the stream
              is over — and if so returns 1 WITHOUT emitting that frame. So
              the last frame decoded is never heard. Samples are floats at
              state + 0x688 + ch*0x34d*4, `fistp` (round to nearest even under
              the CRT's FPU control word 0x27f), `& 0x1ffff`, then 0x00577af0's
              clamp (0x8000..0xffff -> 0x7fff, 0x10000..0x17fff -> 0x8000).
              Channels interleave.

"""
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

FRAME = 432                    # samples per channel per decoded frame
STATE_SIZE = 0x1A7C
VT_STREAM = 0x005949A0
VT_BITREADER = 0x00594A08
FN_OPEN = 0x00577AA0
FN_FILL = 0x00577B20
# Every routine the open + fill path reaches (found by running it: the oracle
# refuses to leave a declared body, so this list is complete for the shipped
# data — a new callee would stop the run with its address).
ALLOW = [0x00578B10, 0x00578AB0, 0x005798E0, 0x00578860, 0x00578790,
         0x00578D00, 0x00578900, 0x005790A0, 0x00579820, 0x00577AF0,
         0x00577BF0, 0x00577AA0]

FLAG_STEREO = 0x01
FLAG_NO_CHANNEL_BIT = 0x04
FLAG_LOWCODEC = 0x10
FLAG_REST = 0x80


from sdt_lowcodec import read_entries, lag1, decode as decode_py  # noqa: E402


class LowCodec:
    def __init__(self, game_dir):
        from x86_oracle import Oracle
        exe = os.path.join(game_dir, "D3DPopTB.exe")
        self.o = Oracle(exe=exe, game_dir=game_dir)

    def decode(self, e, chunk_frames=64):
        """-> (pcm bytes, little-endian int16, channels interleaved; channels)."""
        o = self.o
        o.reset()
        raw = e["raw"]
        size = e["size"]
        ch = 2 if e["flags"] & FLAG_STEREO else 1
        ent = o.alloc(len(raw) + 64)
        o.uc.mem_write(ent, raw)
        obj = o.alloc(0x100)
        state = o.alloc(STATE_SIZE)
        rdr = o.alloc(16)
        o.write(rdr, 4, VT_BITREADER)
        o.write(obj, 4, VT_STREAM)
        o.write(obj + 0x34, 4, ent + 0x28)
        o.write(obj + 0x44, 4, rdr)
        o.write(obj + 0x4C, 4, 1 if e["flags"] & FLAG_NO_CHANNEL_BIT else 0)
        o.write(obj + 0x50, 4, state)
        o.write(obj + 0x54, 4, ch)
        o.write(obj + 0x58, 4, ent + 0x28 + size)
        o.call(FN_OPEN, ent + 0x28, regs={"ecx": obj}, allow=ALLOW)
        nbytes = FRAME * ch * 2 * chunk_frames
        buf = o.alloc(nbytes + 16)
        wr = o.alloc(4)
        pcm = bytearray()
        # A payload of N bytes cannot make more than ~N*8 frames; bound the
        # loop so a misbehaving stream fails loudly instead of spinning.
        for _ in range(size * 8 // chunk_frames + 4):
            done = o.call(FN_FILL, buf, nbytes, wr, regs={"ecx": obj},
                          allow=ALLOW, max_insns=200_000_000)
            got = o.read(wr)
            pcm += bytes(o.uc.mem_read(buf, got))
            if done & 0xFF:
                return bytes(pcm), ch
        raise RuntimeError("entry %d (%s): the stream never ended" % (e["index"], e["name"]))


def main():
    game = sys.argv[1] if len(sys.argv) > 1 else os.path.join(HERE, "..", "oldgamefiles", "extracted")
    path = os.path.join(game, "Sound", "soundd2low.SDT")
    ents = read_entries(path)
    want = [int(a) for a in sys.argv[2:]] or [1, 2, 84, 392]
    codec = LowCodec(game)
    for i in want:
        e = ents[i]
        if not (e["flags"] & FLAG_LOWCODEC) or not e["size"]:
            print("%3d %-14s flags 0x%02x: not a codec entry" % (i, e["name"], e["flags"]))
            continue
        pcm, ch = codec.decode(e)
        frames = len(pcm) // (2 * ch)
        same = decode_py(e) == (pcm, ch)
        print("%3d %-14s %5d Hz ch %d  %6d frames = %.3f s  lag1 %.3f  port %s" % (
            i, e["name"], e["rate"], ch, frames, frames / e["rate"], lag1(pcm, ch),
            "identical" if same else "DIFFERS"))
    return 0


if __name__ == "__main__":
    sys.exit(main())
