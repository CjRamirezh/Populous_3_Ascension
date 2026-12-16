#!/usr/bin/env python3
"""Hold a player-profile conversion to the committed gamedata/, byte for byte.

    python3 tools/release/compare_conversion.py <gamedata.zip> [--require PREFIX ...]
            [--near PREFIX ... [--min-snr DB] [--max-step N]] [--allow PATH ...]

Run from the repo root (the committed files are read as gamedata/...). Fails
when any zip entry differs from its committed file, and when a committed file
under a --require prefix (e.g. media/ fmv/: the ffmpeg steps) is missing from
the zip, which a one-way comparison cannot see. Each difference is classified
(line endings only / content / missing) and content differences of text files
print a short diff. Used by .github/workflows/windows-converter.yml.

--near PREFIX: audio under PREFIX (the drones' MP3s) need not match byte for
byte. LAME and FFmpeg's MP2 decoder run in floating point, and x86 and ARM
round differently, so a Windows build re-encodes the drones a few bytes apart
from the macOS one (which matches the committed files exactly). Such files
pass when both decode, with the ffmpeg on PATH, to the same number of samples
and their difference sits at least --min-snr dB (default 40) below the signal.
PNGs under a --near prefix pass when, at the same size, no pixel's alpha or
premultiplied colour (what reaches the screen) is more than --max-step (default
2) of 255 away: Pillow's Linux build compresses the same pixels differently.
--allow PATH: a file expected to differ, named with its reason in the caller
(media.json lists FMV stills the repo's movie-less game copy cannot produce).
"""
import collections
import difflib
import math
import os
import subprocess
import sys
import tempfile
import zipfile
from array import array


def pcm(data, suffix):
    """Decode audio bytes to interleaved s16 samples with the ffmpeg on PATH.
    Through a WAV file: the shipped minimal ffmpeg has the wav muxer and no
    raw s16le one."""
    import wave
    with tempfile.NamedTemporaryFile(suffix=suffix, delete=False) as f:
        f.write(data)
    out = f.name + ".wav"
    try:
        subprocess.run(["ffmpeg", "-v", "error", "-y", "-i", f.name, "-c:a", "pcm_s16le", out],
                       check=True, capture_output=True)
        with wave.open(out, "rb") as w:
            raw = w.readframes(w.getnframes())
    finally:
        for p in (f.name, out):
            if os.path.exists(p):
                os.remove(p)
    a = array("h")
    a.frombytes(raw)
    return a


def snr_db(ref, got):
    if len(ref) != len(got):
        return None
    try:
        import numpy as np
        r = np.frombuffer(ref, dtype=np.int16).astype(np.float64)
        d = r - np.frombuffer(got, dtype=np.int16).astype(np.float64)
        sig, err = float((r * r).sum()), float((d * d).sum())
    except ImportError:
        sig = err = 0.0
        for x, y in zip(ref, got):
            sig += x * x
            err += (x - y) * (x - y)
    return math.inf if err == 0 else 10 * math.log10(sig / err)


def png_step(ref, got):
    """(largest, mean) difference of alpha and premultiplied colour over two
    PNGs' bytes, in 1/255 steps; None when the sizes differ."""
    import io
    import numpy as np
    from PIL import Image
    px = []
    for d in (ref, got):
        a = np.asarray(Image.open(io.BytesIO(d)).convert("RGBA")).astype(np.float64)
        a[..., :3] *= a[..., 3:] / 255.0
        px.append(a)
    if px[0].shape != px[1].shape:
        return None
    d = np.abs(px[0] - px[1])
    return float(d.max()), float(d.mean())


def main(argv):
    zpath = argv[0]
    opt = lambda k: [argv[i + 1] for i, a in enumerate(argv) if a == k]
    require, near, allow = opt("--require"), opt("--near"), set(opt("--allow"))
    min_snr = float((opt("--min-snr") or ["40"])[0])
    max_step = float((opt("--max-step") or ["2"])[0])
    z = zipfile.ZipFile(zpath)
    names = [n for n in z.namelist() if not n.endswith("/")]
    kinds = collections.Counter()
    bad = 0
    for n in names:
        a = z.read(n)
        b = open(n, "rb").read() if os.path.isfile(n) else None
        if b == a:
            continue
        if n in allow:
            print("  ALLOWED", n, len(a), len(b) if b is not None else "-")
            continue
        if b is not None and any(n.startswith("gamedata/" + p) for p in near) and n.endswith(".png"):
            st = png_step(b, a)
            ok = st is not None and st[0] <= max_step
            print("  NEAR", n, "SIZE DIFFERS" if st is None else
                  "largest step %.2f, mean %.4f" % st, "ok" if ok else "FAIL")
            if ok:
                continue
        elif b is not None and any(n.startswith("gamedata/" + p) for p in near):
            snr = snr_db(pcm(b, os.path.splitext(n)[1]), pcm(a, os.path.splitext(n)[1]))
            ok = snr is not None and snr >= min_snr
            print("  NEAR", n, "same length" if snr is not None else "LENGTH DIFFERS",
                  "" if snr is None else "SNR %.1f dB" % snr, "ok" if ok else "FAIL")
            if ok:
                continue
        bad += 1
        why = ("missing" if b is None else
               "crlf-only" if a.replace(b"\r\n", b"\n") == b.replace(b"\r\n", b"\n") else
               "content")
        kinds[(os.path.splitext(n)[1] or n, why)] += 1
        if why == "missing":
            print("  NOT COMMITTED", n)
        elif why == "content":
            print("  DIFF", n, len(a), len(b))
            if n.endswith((".json", ".txt", ".mtl", ".obj", ".md")):
                al = a.decode("utf-8", "replace").replace("\r\n", "\n").splitlines()
                bl = b.decode("utf-8", "replace").replace("\r\n", "\n").splitlines()
                for line in list(difflib.unified_diff(bl, al, "committed", "converted",
                                                      n=0, lineterm=""))[:16]:
                    print("    " + line[:200])
    have = set(names)
    absent = []
    for pre in require:
        root = os.path.join("gamedata", pre)
        for dp, _dn, fn in os.walk(root):
            for f in fn:
                rel = os.path.join(dp, f).replace(os.sep, "/")
                if rel not in have and not f.endswith((".import", ".uid")):
                    absent.append(rel)
    for n in absent[:40]:
        print("  NOT PRODUCED", n)
    print(f"{len(names)} entries, {bad} differ from the committed gamedata/; "
          f"{len(absent)} committed files under {require or '-'} not produced")
    for (ext, why), c in sorted(kinds.items()):
        print(f"  {c:5d} {ext:10s} {why}")
    return 1 if bad or absent or not names else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
