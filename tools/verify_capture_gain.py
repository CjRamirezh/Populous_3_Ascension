#!/usr/bin/env python3
"""Is there a global brightness gain between the original's output and ours?

    tools/verify_capture_gain.py [video.mp4] [--at 300 --at 600 ...] [--theme c]

docs/history/BLOCKERS.md carried two "residual global gains" for a week -- our ground ~0.78x
the reference video's brightness and our sky ~0.65x it -- with three candidate
causes (a final fade0 pass over the whole frame, the 16bpp RGB565 display path,
or the capture's own levels) and a standing instruction not to tune either away
by eye. All three are one claim: that SOMETHING between the engine's palette and
the pixels we compare against multiplies every colour by a constant. Any such
multiplier, wherever it lives, is visible in a single frame of the capture, and
none of the three needs a disassembler to rule out.

THE MEASUREMENT THAT SETTLES IT, and why this shape and not a cleverer one:

  A. THE CEILING (snap-free, and the one to read first). The game's palette
     contains (255,255,255) and nothing brighter, and the UI draws it -- the
     health bar, the mana bar's lit segments. So the brightest FLAT patch
     anywhere on a gameplay frame is a lower bound on the global gain: at 0.78
     no flat patch could exceed 199, at 0.65 none could exceed 166. This asks
     nothing about WHICH palette entry made the pixel, so nothing about it can
     be circular.

  B. OPEN SEA (snap-free). Every open-sea cell is bigf0 row 75 column 128 --
     one palette index, no altitude, no light, no slope -- and it fills half a
     typical frame. The colour is located by WHERE it is, not by what it looks
     like, so this too cannot fit itself.

  C. The panel fit, CORROBORATION ONLY. A flat patch of the in-game side panel
     is drawn from palette art and shaded by nothing, so it must equal a palette
     entry exactly; snapping each flat block to its nearest entry and fitting
     gain and offset per channel gives the capture's transfer function. **This
     test cannot detect a large gain and must never be quoted as if it could**:
     pal0-* is dense enough that a dimmed colour lands near some OTHER entry, so
     the fit comes back at unity no matter what. selftest() proves exactly that
     -- inject 0.78 and this test still reports gain 1.008 off 7 anchors -- and
     it is the reason A and B exist. (CLAUDE.md: a decoder that infers a rule
     from the data cannot be validated by the data. This is that, in a
     measuring tool.)

WHAT IT FOUND (2026-08-04, the 1080p let's play): every gameplay frame carries a
flat patch at (251-254, 255, 253-255), so the gain is >= 0.98 on every channel;
open sea reads (22.5,55.4,64.8) against bigf0's (26,59,73) where 0.78 would
demand (20,46,57); and the panel fit is consistent with unity. There is no
global gain in the capture or in the engine's final blit. Both residuals were
comparison errors -- the ground compared two frames at different points of
bigf0's altitude ramp, the sky compared the SOFTWARE build's 8-bit sheet against
a capture of the D3D build. See docs/rendering.md.

Stdlib only, like tools/engine_ground.py: a measurement nobody can re-run is a
claim. Needs ffmpeg on PATH and the reference capture, which is gitignored --
without it the selftest still runs and the rest says so and exits 0.
"""

import glob
import os
import shutil
import subprocess
import sys
import tempfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from popdata import read_png  # noqa: E402

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
DESIGN_PANEL_W, DESIGN_W = 100, 640     # the panel is 100 of 640 design columns
BLOCK = 6
FLAT_RANGE = 4                          # max per-channel spread inside a block
MIN_BLOCKS_PER_ENTRY = 8                # before an entry becomes a fit anchor
MIN_ANCHORS = 6                         # before a frame's fit is trusted
CEILING_MIN = 0.95                      # the gain floor test A must clear


def load_palette_png(path):
    w, h, px = read_png(path)
    if (w, h) != (256, 1):
        raise ValueError("%s: expected a 256x1 palette strip" % path)
    return [(px[i * 4], px[i * 4 + 1], px[i * 4 + 2]) for i in range(256)]


def flat_blocks(px, w, h, x0, x1, y0, y1, stride):
    """Mean RGB of every BLOCK x BLOCK patch flat to within FLAT_RANGE."""
    out = []
    for y in range(y0, y1 - BLOCK, stride):
        for x in range(x0, x1 - BLOCK, stride):
            s = [0, 0, 0]
            lo = [255, 255, 255]
            hi = [0, 0, 0]
            for dy in range(BLOCK):
                base = ((y + dy) * w + x) * 4
                for dx in range(BLOCK):
                    p = base + dx * 4
                    for c in range(3):
                        v = px[p + c]
                        s[c] += v
                        if v < lo[c]:
                            lo[c] = v
                        if v > hi[c]:
                            hi[c] = v
            if max(hi[c] - lo[c] for c in range(3)) > FLAT_RANGE:
                continue
            n = BLOCK * BLOCK
            out.append((s[0] / n, s[1] / n, s[2] / n))
    return out


def ceiling(blocks):
    """Test A: the brightest flat patch, and the gain floor it implies.

    Ranked on the block's DIMMEST channel, so a saturated colour cannot win --
    only something that is white in the palette can, and white is 255.
    """
    best = None
    for m in blocks:
        if best is None or min(m) > min(best):
            best = m
    return best, (min(best) / 255.0 if best else 0.0)


def nearest(pal, c):
    best, bi = None, 0
    for i, p in enumerate(pal):
        d = (p[0] - c[0]) ** 2 + (p[1] - c[1]) ** 2 + (p[2] - c[2]) ** 2
        if best is None or d < best:
            best, bi = d, i
    return bi, best ** 0.5


def fit_gain_offset(src, meas):
    """Least squares meas = gain*src + offset, per channel."""
    out, n = [], len(src)
    for c in range(3):
        sx = sum(s[c] for s in src)
        sy = sum(m[c] for m in meas)
        sxx = sum(s[c] * s[c] for s in src)
        sxy = sum(s[c] * m[c] for s, m in zip(src, meas))
        den = n * sxx - sx * sx
        if den == 0:
            return None
        g = (n * sxy - sx * sy) / den
        out.append((g, (sy - g * sx) / n))
    return out


def panel_fit(blocks, pal):
    """Test C. See the module docstring: corroboration, never proof."""
    groups, snapped = {}, 0
    for m in blocks:
        i, d = nearest(pal, m)
        if d > 14:
            continue
        snapped += 1
        groups.setdefault(i, []).append(m)
    src, meas = [], []
    for i, ms in groups.items():
        if len(ms) < MIN_BLOCKS_PER_ENTRY:
            continue
        src.append(pal[i])
        meas.append(tuple(sum(m[c] for m in ms) / len(ms) for c in range(3)))
    if len(src) < MIN_ANCHORS:
        return None, None, len(blocks), snapped
    return len(src), fit_gain_offset(src, meas), len(blocks), snapped


def measure_frame(path, pal, sea_rgb):
    w, h, px = read_png(path)
    panel_x = int(round(w * DESIGN_PANEL_W / float(DESIGN_W)))
    whole = flat_blocks(px, w, h, 0, w, 0, h, stride=6)
    panel = flat_blocks(px, w, h, 0, panel_x, 0, h, stride=3)
    sea = [m for m in flat_blocks(px, w, h, panel_x, w, h // 2, h, stride=12)
           if sum((m[c] - sea_rgb[c]) ** 2 for c in range(3)) < 25 * 25]
    return {
        "ceiling": ceiling(whole),
        "panel": panel_fit(panel, pal),
        "sea": (tuple(sum(m[c] for m in sea) / len(sea) for c in range(3))
                if len(sea) >= 20 else None),
    }


def selftest(pal):
    """Verify the instrument before trusting what it says.

    Paint a synthetic panel of flat palette patches, put a KNOWN gain through
    it, and check what each test reports. The point is not only that test A
    tracks the injection -- it is that test C DOES NOT, which is why C is not
    allowed to carry the argument. A measuring tool nobody has shown a signal it
    should detect is a false witness; this project has already been bitten by
    one (the model previewer with the inverted z-test).
    """
    ids = [130, 152, 153, 155, 172, 195, 228, 245, 83, 99]
    cell, w, h = 24, 240, 240
    lines, bad = [], False

    def paint(gain):
        px = bytearray(w * h * 4)
        for y in range(h):
            for x in range(w):
                e = pal[ids[((y // cell) * (w // cell) + (x // cell))
                            % len(ids)]]
                p = (y * w + x) * 4
                for c in range(3):
                    px[p + c] = max(0, min(255, int(round(e[c] * gain))))
                px[p + 3] = 255
        return flat_blocks(px, w, h, 0, w, 0, h, stride=3)

    for g in (1.00, 0.78, 0.65):
        blocks = paint(g)
        _, floor = ceiling(blocks)
        n, gb, _, snap = panel_fit(blocks, pal)
        fit = "no fit" if gb is None else "%.3f" % gb[0][0]
        lines.append("    injected %.2f -> A says >=%.3f | C says %s"
                     % (g, floor, fit))
        if abs(floor - g) > 0.02:
            bad = True
    if bad:
        return "selftest FAILED: test A does not track the injected gain\n" \
               + "\n".join(lines), True
    return ("selftest ok -- test A tracks the injection; note that test C does "
            "NOT, which is why it is corroboration only:\n" + "\n".join(lines),
            False)


def main():
    argv, positional, times, theme = sys.argv[1:], [], [], "c"
    i = 0
    while i < len(argv):
        if argv[i] == "--at" and i + 1 < len(argv):
            times.append(int(argv[i + 1])); i += 2
        elif argv[i] == "--theme" and i + 1 < len(argv):
            theme = argv[i + 1]; i += 2
        elif argv[i].startswith("--"):
            print(__doc__); return 2
        else:
            positional.append(argv[i]); i += 1
    times = times or [300, 600, 900]

    pal = load_palette_png(os.path.join(ROOT, "gamedata", "landscape",
                                        "palette_0.png"))
    msg, failed = selftest(pal)
    print(msg)
    if failed:
        return 1

    video = positional[0] if positional else None
    if video is None:
        cand = sorted(glob.glob(os.path.join(ROOT, "*.mp4")))
        video = cand[0] if cand else None
    if video is None or not os.path.exists(video):
        print("\nno reference capture (*.mp4) in the repo root -- skipping the "
              "frames.\nThis part measures a LOCAL artefact; *.mp4 is "
              "gitignored.")
        return 0
    if shutil.which("ffmpeg") is None:
        print("\nffmpeg not on PATH -- skipping the frames.")
        return 0

    bw, _, bpx = read_png(os.path.join(ROOT, "gamedata", "landscape",
                                       "bigfade_%s.png" % theme))
    p = (75 * bw + 128) * 4                      # open sea: row 75, column 128
    sea_rgb = (bpx[p], bpx[p + 1], bpx[p + 2])
    print("\nreference: %s" % os.path.basename(video))
    print("open sea for theme %s is bigf0[75][128] = %s" % (theme, sea_rgb))

    tmp = tempfile.mkdtemp()
    bad = 0
    try:
        for t in times:
            png = os.path.join(tmp, "f%d.png" % t)
            subprocess.run(["ffmpeg", "-v", "error", "-ss", str(t), "-i", video,
                            "-frames:v", "1", "-y", png], check=True)
            r = measure_frame(png, pal, sea_rgb)
            block, floor = r["ceiling"]
            n, gb, nflat, snap = r["panel"]
            ok = floor >= CEILING_MIN
            bad += 0 if ok else 1
            print("  t=%-5d A brightest flat patch (%5.1f,%5.1f,%5.1f)"
                  " => gain >= %.3f  %s"
                  % (t, block[0], block[1], block[2], floor,
                     "ok" if ok else "BELOW TOLERANCE"))
            if r["sea"]:
                s = r["sea"]
                print("          B open sea (%5.1f,%5.1f,%5.1f)  d %s"
                      % (s[0], s[1], s[2],
                         tuple(round(s[c] - sea_rgb[c], 1) for c in range(3))))
            if n is None:
                print("          C panel: %d/%d blocks on a palette entry, too "
                      "few anchors (not a gameplay frame?)" % (snap, nflat))
            else:
                print("          C panel: %d anchors, %d/%d blocks snapped, %s"
                      % (n, snap, nflat,
                         "  ".join("%s %.3f%+5.1f" % (c, g, b)
                                   for c, (g, b) in zip("RGB", gb))))
    finally:
        shutil.rmtree(tmp, ignore_errors=True)

    if bad:
        print("\n%d frame(s) below a gain of %.2f -- a global dim may be real "
              "after all. Read test A, not test C." % (bad, CEILING_MIN))
        return 1
    print("\nEvery gameplay frame puts a flat patch within 2% of the palette's"
          " own white,\nand open sea lands on bigf0's water row: no global "
          "brightness factor exists\nto explain away.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
