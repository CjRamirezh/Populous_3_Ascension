#!/usr/bin/env python3
"""Hold the plain-Python low-quality sound codec to the exe's own decoder.

    tools/test_sdt_lowcodec.py          # quick: suite run (~15 s with the game)
    tools/test_sdt_lowcodec.py --all    # also RUN the exe on all 414 entries

tools/sdt_lowcodec.py is a port of D3DPopTB.exe's low-bank codec
(docs/formats/sdt-lowcodec.md); tools/sdt_lowcodec_oracle.py executes the
exe's own routines in Unicorn. A port of float code is only right if it is
right to the BIT, so every check here compares bytes, never a tolerance:

  * known answers for three synthetic payloads (pseudo-random bytes, so every
    residual code, both channel layouts, flag 0x04, and the int16 clamp AND
    its wrap above 0x10000 get exercised). The digests were produced by the
    Unicorn oracle, so this part needs neither the game nor Unicorn;
  * the int16 conversion's boundaries (fistp's round-half-even, 0x577af0);
  * with the game present: the embedded tables against the exe's bytes, and
    all 414 compressed entries against the committed gamedata/audio/sfx_low
    WAVs (drift: the converter must reproduce what is committed);
  * with the game AND Unicorn present: a sample of real entries decoded both
    ways (--all: every one of the 414), byte for byte.

Perturbations (done by hand when the port was written, 2026-11-29), each
run against this file: truncating instead of fistp's rounding, dropping the
interpolated-phase gain halving, or rounding the lattice recursion's running
value to float at every step each fail the synthetic digests, all five
sampled oracle entries and 389-414 of the committed WAVs. Re-summing the
synthesis filter's 12 products in slot order 0..11 instead of the exe's
unrolled order changes NO byte anywhere: the products are exact in double
and the accumulator has ~29 bits of headroom over the float32 it is rounded
to. The port keeps the exe's order regardless.
"""
import glob
import hashlib
import os
import struct
import sys
import wave

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import sdt_lowcodec as L  # noqa: E402

PROJ = os.path.dirname(HERE)
GAME = os.environ.get("POP_GAME_DIR") or os.path.join(PROJ, "oldgamefiles", "extracted")

passed = failed = 0


def check(ok, what):
    global passed, failed
    if ok:
        passed += 1
    else:
        failed += 1
        print("FAIL:", what)


def synth_entry(seed, flags, n):
    """A codec entry whose payload is n pseudo-random bytes (an LCG)."""
    x = seed
    b = bytearray()
    for _ in range(n):
        x = (x * 1103515245 + 12345) & 0x7FFFFFFF
        b.append((x >> 16) & 0xFF)
    hdr = (struct.pack("<II", 0x28, n) + b"synthetic".ljust(16, b"\0")
           + struct.pack("<HBBIII", 11025, 16, flags, 0, 0, 0))
    return {"index": -1, "name": "synthetic", "size": n, "flags": flags,
            "rate": 11025, "raw": hdr + bytes(b)}


# (seed, flags, payload bytes) -> (pcm bytes, sha256), from the Unicorn oracle.
SYNTH = [
    ((1, 0x12, 4000), 44928, "c6f6cb6f72ab7e6ab0c69e28a2158fb3fcb7ecde73f5a6e4d57953aacf1242c1"),
    ((7, 0x13, 4000), 58752, "c981bc027bb492928f423a0596bcf07cd5bebc0c92c698efaedbcccc6f10f582"),
    ((99, 0x16, 3000), 21600, "694d091c627e7e86b4c76767ac0afc4371ede6cfd86080edb3bc14d56040a92d"),
]


def test_synthetic():
    for args, n, digest in SYNTH:
        pcm, ch = L.decode(synth_entry(*args))
        check(len(pcm) == n and hashlib.sha256(pcm).hexdigest() == digest,
              "synthetic %r: %d bytes %s" % (args, len(pcm), hashlib.sha256(pcm).hexdigest()))


def test_int16():
    cases = [(0.0, 0), (2.5, 2), (3.5, 4), (-2.5, 0xFFFE), (32767.0, 0x7FFF),
             (32767.5, 0x7FFF),          # rounds to 32768 -> clamp 0x7fff
             (40000.0, 0x7FFF), (65535.0, 0x7FFF),
             (65536.0, 0x8000),          # 0x10000..0x17fff -> 0x8000 (a wrap)
             (98303.0, 0x8000), (98304.0, 0x8000),  # 0x18000 & 0xffff
             (100000.0, 100000 & 0xFFFF),
             (-1.0, 0xFFFF), (-32768.0, 0x8000), (-32769.0, 0x8000),
             (float("inf"), 0), (float("nan"), 0), (3e9, 0)]
    for v, want in cases:
        check(L._to_int16(v) == want, "_to_int16(%r) = %#x, want %#x" % (v, L._to_int16(v), want))


def exe_bytes(addr, n):
    import pefile
    pe = pefile.PE(os.path.join(GAME, "D3DPopTB.exe"), fast_load=True)
    base = pe.OPTIONAL_HEADER.ImageBase
    return bytes(pe.get_memory_mapped_image()[addr - base:addr - base + n])


def test_tables():
    try:
        import pefile  # noqa: F401
    except ImportError:
        print("SKIP tables: pefile not installed")
        return
    for name, addr, n in (("Q6", 0x5EB5E8, 256), ("Q5", 0x5EB628, 128),
                          ("LUT", 0x5EB6E8, 512), ("REC", 0x5EB8E8, 29 * 12),
                          ("CONST", 0x594D20, 36)):
        mine = bytes.fromhex("".join(getattr(L, name + "_HEX")))
        check(mine == exe_bytes(addr, n), "table %s differs from the exe at %#x" % (name, addr))
    check(exe_bytes(0x5EB5C0, 36) == struct.pack("<9I", *[(1 << i) - 1 for i in range(9)]),
          "bit mask table 0x5eb5c0 is not (1<<n)-1")


def codec_entries():
    ents = L.read_entries(os.path.join(GAME, "Sound", "soundd2low.SDT"))
    return [e for e in ents if e["size"] and e["flags"] & L.FLAG_LOWCODEC]


def test_committed(jobs):
    bad = []
    for e in jobs:
        files = glob.glob(os.path.join(PROJ, "gamedata", "audio", "sfx_low", "%03d_*.wav" % e["index"]))
        if len(files) != 1:
            bad.append((e["index"], "no wav"))
            continue
        w = wave.open(files[0])
        ref = w.readframes(w.getnframes())
        pcm, ch = L.decode(e)
        if pcm != ref or w.getnchannels() != ch:
            bad.append((e["index"], e["name"]))
    check(len(jobs) == 414, "expected 414 codec entries, got %d" % len(jobs))
    check(not bad, "port differs from committed sfx_low WAVs: %r" % bad[:10])
    print("  port vs committed WAVs: %d entries, %d differ" % (len(jobs), len(bad)))


_ORACLE = None


def _oracle_init():
    global _ORACLE
    from sdt_lowcodec_oracle import LowCodec
    _ORACLE = LowCodec(GAME)


def _oracle_job(e):
    return e["index"], _ORACLE.decode(e) == L.decode(e)


def test_oracle(jobs, everything):
    try:
        import unicorn  # noqa: F401
    except ImportError:
        print("SKIP oracle: unicorn not installed")
        return
    if not everything:
        # Short mono, stereo, 22050 Hz, and the first/last entries.
        want = {1, 2}
        stereo = [e["index"] for e in jobs if e["flags"] & L.FLAG_STEREO]
        fast = [e["index"] for e in jobs if e["rate"] == 22050]
        want |= set(stereo[:1]) | set(fast[:1]) | {jobs[-1]["index"]}
        jobs = [e for e in jobs if e["index"] in want]
        _oracle_init()
        res = [_oracle_job(e) for e in jobs]
    else:
        import multiprocessing
        import test_sdt_lowcodec as me
        with multiprocessing.get_context("spawn").Pool(
                min(4, os.cpu_count() or 1), initializer=me._oracle_init) as pool:
            res = list(pool.imap_unordered(me._oracle_job, jobs, chunksize=2))
    bad = [i for i, same in res if not same]
    check(not bad, "port differs from the exe (Unicorn) on entries %r" % bad)
    print("  port vs exe (Unicorn): %d entries, %d differ" % (len(res), len(bad)))


def main():
    everything = "--all" in sys.argv
    test_synthetic()
    test_int16()
    if os.path.exists(os.path.join(GAME, "Sound", "soundd2low.SDT")):
        test_tables()
        jobs = codec_entries()
        test_committed(jobs)
        test_oracle(jobs, everything)
    else:
        print("SKIP game checks: no %s" % GAME)
    print("test_sdt_lowcodec: %d passed, %d failed" % (passed, failed))
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
