#!/usr/bin/env python3
"""Footage panel reader: population number, population gauge and the spell
charge-rate ("mana") bar, read out of the let's-play videos over time.

    tools/footage_panel.py read  <video.mp4> <out.csv> [--fps 2] [--keep-raw]
    tools/footage_panel.py selftest <dir-of-renders> <out-report.json>
    tools/footage_panel.py sheet <csv-dir> <out.png>

Everything here is held to decoded geometry (docs/formats/panel-layout.md,
docs/tools/footage-panel.md), never fitted to a frame:

* the lets-play frame is the game's 4:3 picture, 960x720, pillarboxed into
  1280x720 at x=160. The ENGINE's own screen width W (800, 1024, ...) is
  unknown per video and is FITTED per video from the digits (see fit_video);
  every rect is then the engine's `v * W / 640` conversion of the decoded
  design rect, times the video-per-engine-pixel factor 960 / W.
* population number: the gauge cell's count (element 13, paint 0x404ae0): the
  engine's bitmap font 4 (font 6 from 100 up), centred in the cell, bottom
  edge flush, glyph advance = glyph rect width. Read by template matching
  strings 1..255 rendered from gamedata/ui_fonts, at the fitted scale.
* population gauge: green over white, filled from the bottom; fraction =
  (heads + 1) / limit, solid red at the cap (docs section "population gauge").
* mana bar: the spell CHARGE-RATE gauge, element 20, one lit line every 2
  engine px, two zones (first 200/256 white / grey, last 56/256 teal /
  dark teal), red when starved. Fill fraction = lit width / inner width,
  measured as the mean lit-ness of each zone against levels calibrated on our
  own render put through the same degradation (self-test).

The instrument is not trusted until `selftest` reports its error on our own
panel at known values, degraded to the footage's resolution and compression.
"""
import argparse
import csv
import json
import os
import subprocess
import sys

import cv2
import numpy as np

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
GAME_X0, GAME_W, GAME_H = 160, 960, 720
# crop we keep per sample: covers the units row, the counts and the bar
CX0, CY0, CW, CH = 152, 200, 168, 120

# decoded design rects (panel-layout.md), (x, y, w, h)
GAUGE = (0, 153, 15, 36)
MANA = (4, 190, 92, 13)
SPLIT = 200.0 / 256.0

# palette colours, RGB (panel-layout.md, pal0-0): NAMED[0] white, [3] green,
# [2] red; charge bar zone table indices 130/175/231/225, track 172
WHITE = np.array([255, 255, 255], np.float32)
GREEN = np.array([47, 171, 99], np.float32)
RED = np.array([255, 37, 0], np.float32)

_FONTS = None


def _fonts():
    global _FONTS
    if _FONTS is None:
        meta = json.load(open(os.path.join(ROOT, 'gamedata/ui_fonts/fonts.json')))['fonts']
        _FONTS = {}
        for k in (4, 6):
            im = cv2.imread(os.path.join(ROOT, 'gamedata/ui_fonts/font%d.png' % k),
                            cv2.IMREAD_UNCHANGED)
            _FONTS[k] = (im, meta[str(k)]['rects'])
    return _FONTS


def text_rgba(text, font):
    im, rects = _fonts()[font]
    parts = []
    for c in text:
        r = rects[str(ord(c) - 32)]
        parts.append(im[:, r[0]:r[0] + r[2]])
    return np.hstack(parts)


def design_rect(rect, W):
    """Engine pixel rect (x0, y0, x1, y1) of a design rect at screen width W."""
    H = W * 3 // 4
    x, y, w, h = rect
    return (x * W // 640, y * H // 480, (x + w) * W // 640, (y + h) * H // 480)


def to_video(v, W):
    return v * (GAME_W / W)


# ---------------------------------------------------------------- digits

# wallpaper colour (BGR) the candidates sit on; NCC is invariant to a flat
# gain/offset, only glyph contrast against it matters
GOLD = np.array([20.0, 128.0, 150.0], np.float32)
_TPL = {}


def _geom(W, dx, dy, m):
    """Window (video px, in the crop frame) the count is read from."""
    x0e, y0e, x1e, y1e = design_rect(GAUGE, W)
    sc = GAME_W / W
    cxv = to_video((x0e + x1e) / 2.0, W) + GAME_X0 - CX0 + dx
    byv = to_video(y1e, W) - CY0 + dy
    hw = int(round(10 * sc)) + m + 2
    top = int(round(byv - 10 * sc)) - m - 2
    bot = int(round(byv)) + m + 2
    x0 = int(round(cxv)) - hw
    return (x0e, y0e, x1e, y1e), sc, (top, bot, x0, x0 + 2 * hw), dx, dy


def _candidate(n, W, dx, dy, m, bg):
    """Grey rendering of count n (n < 0: blank) as the footage pipeline would
    show it: the glyphs drawn into an ENGINE-resolution canvas at the engine's
    integer placement (x = x1 + (x2 - width - x1) / 2, y = y2 - 10), then
    resampled to the 960x720 picture with the same bicubic scale and sub-pixel
    registration as the whole frame. Cached per (n, W, dx, dy)."""
    key = (n, W, dx, dy, m, tuple(int(v) for v in bg))
    if key in _TPL:
        return _TPL[key]
    (x0e, y0e, x1e, y1e), sc, (top, bot, wx0, wx1), _, _ = _geom(W, dx, dy, m)
    # engine canvas covering the window with a margin
    ex0 = int(np.floor((wx0 + CX0 - GAME_X0) / sc)) - 2
    ex1 = int(np.ceil((wx1 + CX0 - GAME_X0) / sc)) + 2
    ey0 = int(np.floor((top + CY0) / sc)) - 2
    ey1 = int(np.ceil((bot + CY0) / sc)) + 2
    canvas = np.empty((ey1 - ey0, ex1 - ex0, 3), np.float32)
    canvas[:] = bg
    if n >= 0:
        font = 4 if (n < 100 and W >= 640) else 6
        # the engine's count strings: "%02d" below 100, "%03d" from 100 up
        # (panel-layout.md, D3D 0x5cd2c8 / 0x5cd2d4)
        t = text_rgba('%02d' % n if n < 100 else '%03d' % n, font).astype(np.float32)
        th, tw = t.shape[:2]
        # engine placement: left + (right - width - left) / 2, C truncation
        xe = x0e + int((x1e - tw - x0e) / 2)
        ye = y1e - 10
        cx, cy = xe - ex0, ye - ey0
        a = t[..., 3:4] / 255.0
        reg = canvas[cy:cy + th, cx:cx + tw]
        canvas[cy:cy + th, cx:cx + tw] = t[..., :3] * a + reg * (1 - a)
    # engine px (i, j) centre -> video px: (i + .5) * sc - .5 (+ offsets)
    tx = (ex0 + 0.5) * sc - 0.5 + GAME_X0 - CX0 - wx0
    ty = (ey0 + 0.5) * sc - 0.5 - CY0 - top
    M = np.array([[sc, 0, tx], [0, sc, ty]], np.float32)
    out = cv2.warpAffine(canvas, M, (wx1 - wx0, bot - top), flags=cv2.INTER_CUBIC,
                         borderMode=cv2.BORDER_REPLICATE)
    g = cv2.cvtColor(np.clip(out, 0, 255).astype(np.uint8), cv2.COLOR_BGR2GRAY)
    _TPL[key] = g
    return g


def read_count(crop, W, dx=0.0, dy=0.0, candidates=range(0, 256), m=2):
    """Best and second-best count in a crop (BGR, CH x CW). Every candidate
    is rendered through `_candidate` onto the SAME
    window, so a missing or extra glyph costs correlation (a bare glyph
    template matches any stroke, `1` above all). Shifts of +-m px are searched.
    Returns (n, score, second_score, second_n)."""
    _, sc, (top, bot, wx0, wx1), _, _ = _geom(W, dx, dy, m)
    if top < 0 or wx0 < 0 or bot > crop.shape[0] or wx1 > crop.shape[1]:
        return -2, 0.0, 0.0, -2
    win = crop[top:bot, wx0:wx1]
    bg = GOLD
    g = cv2.cvtColor(win, cv2.COLOR_BGR2GRAY)
    res = []
    for n in candidates:
        tg = _candidate(n, W, dx, dy, m, bg)
        tc = tg[m:-m, m:-m]
        r = cv2.matchTemplate(g, tc, cv2.TM_CCOEFF_NORMED)
        res.append((float(r.max()), n))
    res.sort(reverse=True)
    if len(res) < 2:
        return -2, 0.0, 0.0, -2
    return res[0][1], res[0][0], res[1][0], res[1][1]


# ---------------------------------------------------------------- gauge

def pop_gauge(crop, W, dx=0.0, dy=0.0):
    """(fraction green 0..1, state) from the population gauge. state is
    'bar', 'red' (solid red: at the cap) or 'none'."""
    x0, y0, x1, y1 = design_rect(GAUGE, W)
    c = 2 if W >= 640 else 1
    ix0, iy0, ix1, iy1 = x0 + 4 + c, y0 + 4 + c, x1 - 4 - c, y1 - 10 - c
    s = GAME_W / W
    vx0 = (to_video(ix0, W) + GAME_X0 - CX0) + dx
    vx1 = (to_video(ix1, W) + GAME_X0 - CX0) + dx
    vy0 = to_video(iy0, W) - CY0 + dy
    vy1 = to_video(iy1, W) - CY0 + dy
    xa, xb = int(round(vx0 + 1)), int(round(vx1 - 1))
    ya, yb = int(round(vy0)), int(round(vy1))
    if xb <= xa or yb <= ya + 3:
        return 0.0, 'none'
    patch = crop[ya:yb, xa:xb][..., ::-1].astype(np.float32)   # RGB
    col = np.median(patch, axis=1)                                # per-row colour
    # classify rows by nearest of white / green / red
    protos = np.stack([WHITE, GREEN, RED])
    d = ((col[:, None, :] - protos[None]) ** 2).sum(2)
    lab = d.argmin(1)
    # solid red: most rows red
    if (lab == 2).mean() > 0.6:
        return 1.0, 'red'
    # sub-pixel: per-row green weight along the white->green axis
    axis = GREEN - WHITE
    t = ((col - WHITE) @ axis) / float(axis @ axis)
    t = np.clip(t, 0, 1)
    # a row nearest neither white nor green (frame, wallpaper) is dropped
    ok = d.min(1) < 60 ** 2 * 3
    if ok.sum() < 3:
        return 0.0, 'none'
    return float(t[ok].sum() / ok.sum()), 'bar'


# ---------------------------------------------------------------- charge bar

# levels measured by `selftest` calibration on our own degraded render; the
# footage values are the same pipeline's output (see docs). RGB.
BAR_LEVELS = {'lo': None, 'hi': None}


def bar_geometry(W, dx=0.0, dy=0.0):
    x0, y0, x1, y1 = design_rect(MANA, W)
    inset = 2
    xl = x0 + inset
    xr = x1 - inset
    iw = xr - xl
    split = int(np.floor(SPLIT * iw))
    s = GAME_W / W
    f = lambda v: to_video(v, W) + GAME_X0 - CX0
    return {
        'xl': f(xl) + dx, 'xr': f(xr) + dx, 'xs': f(xl + split) + dx,
        'ya': to_video(y0 + 4, W) - CY0 + dy, 'yb': to_video(y1 - 4, W) - CY0 + dy,
    }


def bar_profile(crop, W, dx=0.0, dy=0.0):
    g = bar_geometry(W, dx, dy)
    ya, yb = int(round(g['ya'])), int(round(g['yb']))
    xl, xs, xr = int(round(g['xl'])) + 1, int(round(g['xs'])), int(round(g['xr'])) - 1
    if yb <= ya or xr <= xl:
        return None
    rgb = crop[ya:yb][..., ::-1].astype(np.float32).mean(0)     # per-column RGB
    return rgb, xl, xs, xr


def bar_raw(crop, W, dx=0.0, dy=0.0):
    """Raw bar measurements: (lo, hi, starved) where lo is the mean luma over
    the first-zone columns and hi the mean green channel over the second-zone
    columns, or None when the bar is off the crop."""
    p = bar_profile(crop, W, dx, dy)
    if p is None:
        return None
    rgb, xl, xs, xr = p
    lo = rgb[xl:xs]
    hi = rgb[xs:xr]
    if len(lo) < 4 or len(hi) < 2:
        return None
    luma = float((lo @ np.array([0.299, 0.587, 0.114], np.float32)).mean())
    # starved: every line pal 139 (255,37,0) -> red channel far above green
    red = bool((lo[:, 0].mean() - lo[:, 1].mean()) > 40 and lo[:, 0].mean() > 80)
    return luma, float(hi[:, 1].mean()), red, len(lo), len(hi)


def fill_from(lo, hi, wl, wh, levels):
    """Fill 0..1 from the raw zone means: each zone's lit-ness against the
    calibrated lit and unlit levels, weighted by the zone's width."""
    Ll = np.clip((lo - levels['lo_unlit']) / (levels['lo_lit'] - levels['lo_unlit']), 0, 1)
    Lh = np.clip((hi - levels['hi_unlit']) / (levels['hi_lit'] - levels['hi_unlit']), 0, 1)
    return float((Ll * wl + Lh * wh) / (wl + wh))   # zone weights 200:56, SPLIT


def bar_fill(crop, W, levels, dx=0.0, dy=0.0):
    r = bar_raw(crop, W, dx, dy)
    if r is None:
        return 0.0, 'none', 0.0, 0.0
    lo, hi, red, wl, wh = r
    if red:
        return 0.0, 'starved', lo, hi
    return fill_from(lo, hi, 200, 56, levels), 'ok', lo, hi


# ---------------------------------------------------------------- presence

def panel_present(crop):
    """Fraction of the wallpaper patch right of the units row that is the
    panel's gold. The patch (design 20..70 x 160..172) holds no widget."""
    W = 800
    x0, y0, x1, y1 = design_rect((20, 160, 50, 12), W)
    a = int(to_video(x0, W) + GAME_X0 - CX0)
    b = int(to_video(x1, W) + GAME_X0 - CX0)
    c = int(to_video(y0, W) - CY0)
    d = int(to_video(y1, W) - CY0)
    p = crop[c:d, a:b].reshape(-1, 3).astype(np.int32)
    if p.size == 0:
        return 0.0
    B, G, R = p[:, 0], p[:, 1], p[:, 2]
    gold = (B < 90) & (G > 90) & (G < 190) & (R > 130) & (R > G + 10)
    return float(gold.mean())


# ---------------------------------------------------------------- video IO

BLANK_INK = 0.04     # selftest: blank cell 0.025, 'ink' of a 01 count 0.069
DEFAULT_LEVELS = {'lo_lit': 133.0, 'lo_unlit': 30.0, 'hi_lit': 129.0, 'hi_unlit': 43.0}
WS = (640, 800, 1024, 1152, 1280)


def frames(video, fps):
    """Yield (t, crop) at fps from one ffmpeg pipe; nothing is kept."""
    cmd = ['ffmpeg', '-v', 'error', '-threads', '2', '-i', video, '-vf',
           'fps=%g,crop=%d:%d:%d:%d' % (fps, CW, CH, CX0, CY0),
           '-f', 'rawvideo', '-pix_fmt', 'bgr24', '-']
    p = subprocess.Popen(cmd, stdout=subprocess.PIPE)
    n = CW * CH * 3
    i = 0
    try:
        while True:
            buf = p.stdout.read(n)
            if len(buf) < n:
                break
            yield i / fps, np.frombuffer(buf, np.uint8).reshape(CH, CW, 3)
            i += 1
    finally:
        p.stdout.close()
        p.terminate()
        p.wait()


def stripe_period(crops):
    """Median spectral period (video px) of the charge bar's lit lines over
    the crops that show a lit bar. The lines are one per 2 ENGINE px, so the
    period is 2 * 960 / W and names the engine's screen width W independently
    of the digits (which cannot separate neighbouring W reliably)."""
    g = bar_geometry(800)
    ya, yb = int(g['ya']), int(g['yb'])
    xl, xs = int(g['xl']) + 2, int(g['xs']) - 2
    per = []
    for c in crops:
        prof = c[ya:yb, xl:xs].astype(np.float32).mean((0, 2))
        if prof.std() < 40:
            continue
        prof -= prof.mean()
        P = np.abs(np.fft.rfft(prof * np.hanning(len(prof)), 2048)) ** 2
        fr = np.fft.rfftfreq(2048)
        sel = (fr > 0.2) & (fr < 0.5)
        per.append(1.0 / fr[np.argmax(P * sel)])
    return float(np.median(per)) if per else None


def fit_video(samples):
    """(W, dx, dy, mean best-digit score, stripe period). W comes from the
    stripe period (nearest of WS); the offsets maximise the digit
    correlation."""
    per = stripe_period(samples)
    W = 800
    if per is not None:
        W = min(WS, key=lambda w: abs(2.0 * GAME_W / w - per))
    best = None
    for dx in (-1, 0, 1, 2, 3):
        for dy in (-3, -2, -1, 0, 1):
            tot = 0.0
            for c in samples:
                n, sc, _, _ = read_count(c, W, dx, dy, candidates=range(1, 200, 3))
                tot += sc
            if best is None or tot > best[3]:
                best = (W, dx, dy, tot / len(samples), per)
    return best


def ink_fraction(crop, W, dx, dy, m=2):
    """Share of the count window's pixels well above the wallpaper's grey: the
    engine draws no count at all for 0 heads (the cell is empty), so a window
    with no cream ink is a confident 0, not a failed read."""
    _, sc, (top, bot, wx0, wx1), _, _ = _geom(W, dx, dy, m)
    if top < 0 or wx0 < 0 or bot > crop.shape[0] or wx1 > crop.shape[1]:
        return 1.0
    g = cv2.cvtColor(crop[top:bot, wx0:wx1], cv2.COLOR_BGR2GRAY).astype(np.float32)
    return float((g - np.median(g) > 45).mean())


def read_frame(crop, W, dx, dy, levels):
    pres = panel_present(crop)
    if pres < 0.5:
        return {'panel': round(pres, 2)}
    n, sc, sc2, n2 = read_count(crop, W, dx, dy)
    if ink_fraction(crop, W, dx, dy) < BLANK_INK:
        n, sc, sc2 = 0, 1.0, 1.0       # nothing drawn: a confident zero
    gfrac, gstate = pop_gauge(crop, W, dx, dy)
    mfill, mstate, mlo, mhi = bar_fill(crop, W, levels, dx, dy)
    return {'panel': round(pres, 2), 'pop': n, 'pop_score': round(sc, 3),
            'pop_margin': round(sc - sc2, 3), 'gauge': round(gfrac, 3),
            'gauge_state': gstate, 'mana': round(mfill, 3), 'mana_state': mstate,
            'bar_lo': round(mlo, 1), 'bar_hi': round(mhi, 1)}


FIELDS = ['t', 'panel', 'pop', 'pop_score', 'pop_margin', 'gauge', 'gauge_state',
          'mana', 'mana_state', 'bar_lo', 'bar_hi']


def read_video(video, out, fps=2.0, levels=None, fixed=None, max_s=None):
    levels = levels or DEFAULT_LEVELS
    buf, rows, params = [], [], fixed
    for t, crop in frames(video, fps):
        if max_s and t > max_s:
            break
        if params is None:
            buf.append((t, crop.copy()))
            good = [c for (_, c) in buf if panel_present(c) >= 0.5]
            if len(good) >= 120:
                params = fit_video(good[::10][:12])
                print('fit', params, file=sys.stderr)
                for (tt, cc) in buf:
                    r = read_frame(cc, params[0], params[1], params[2], levels)
                    r['t'] = tt
                    rows.append(r)
                buf = []
            continue
        r = read_frame(crop, params[0], params[1], params[2], levels)
        r['t'] = t
        rows.append(r)
    if params is None:
        good = [c for (_, c) in buf if panel_present(c) >= 0.5]
        if len(good) >= 8:
            params = fit_video(good[::max(1, len(good) // 12)][:12])
            for (tt, cc) in buf:
                r = read_frame(cc, params[0], params[1], params[2], levels)
                r['t'] = tt
                rows.append(r)
    with open(out, 'w', newline='') as fh:
        if params is None:
            fh.write('no panel found\n')
            return None
        w = csv.DictWriter(fh, fieldnames=FIELDS)
        w.writeheader()
        for r in rows:
            w.writerow(r)
    return params


# ---------------------------------------------------------------- self-test

def build_degraded(renders, backdrop, work, secs_per_state=1.0, bitrate='1300k',
                   engine_w=800, lossy=True):
    """Put our own panel renders (engine_w x engine_w*3/4 PNGs, s%03d.png) through
    the footage's pipeline: upscale to the 960x720 game picture, paste into a
    REAL footage excerpt (so the encoder sees a moving scene beside the panel),
    encode at the footage's bitrate. Returns the mp4 path. lossy=False writes
    a near-lossless encode (the 'clean' control)."""
    os.makedirs(work, exist_ok=True)
    n = len(json.load(open(os.path.join(renders, 'states.json'))))
    out = os.path.join(work, 'degraded_%s.mp4' % ('lossy' if lossy else 'clean'))
    panel_w = int(round(100 * GAME_W / 640))
    flt = ('[1:v]scale=%d:%d:flags=bicubic,crop=%d:%d:0:0,fps=24[p];'
           '[0:v][p]overlay=%d:0:shortest=1' % (GAME_W, GAME_H, panel_w, GAME_H, GAME_X0))
    enc = (['-c:v', 'libx264', '-b:v', bitrate, '-maxrate', bitrate, '-bufsize', '2600k',
            '-preset', 'medium', '-pix_fmt', 'yuv420p'] if lossy else
           ['-c:v', 'libx264', '-crf', '4', '-pix_fmt', 'yuv420p'])
    cmd = ['ffmpeg', '-v', 'error', '-y', '-ss', '600', '-t', str(n * secs_per_state),
           '-i', backdrop, '-framerate', str(1.0 / secs_per_state), '-i',
           os.path.join(renders, 's%03d.png'), '-filter_complex', flt, '-r', '24'] + enc + [out]
    subprocess.run(cmd, check=True)
    return out


def selftest(renders, backdrop, work, report, secs_per_state=1.0, bitrate='1300k'):
    truth = json.load(open(os.path.join(renders, 'states.json')))
    out = {}
    levels = None
    for lossy in (False, True):
        mp4 = build_degraded(renders, backdrop, work, secs_per_state, bitrate=bitrate, lossy=lossy)
        csvp = os.path.join(work, 'st_%s.csv' % ('lossy' if lossy else 'clean'))
        params = read_video(mp4, csvp, fps=4.0)
        rows = list(csv.DictReader(open(csvp)))
        # steady samples only: second half of each state's second
        use = []
        for r in rows:
            t = float(r['t'])
            k = int(t / secs_per_state)
            ph = t / secs_per_state - k
            if k < len(truth) and 0.4 <= ph < 0.95 and r.get('pop') not in (None, ''):
                use.append((truth[k], r))
        if levels is None:
            # calibrate bar levels on the CLEAN pass using only the mana=0 and
            # mana=1 states (indices 0 and 1); everything else is held out
            lo_e = [float(r['bar_lo']) for (tr, r) in use if tr['mana'] == 0.0]
            lo_f = [float(r['bar_lo']) for (tr, r) in use if tr['mana'] == 1.0]
            hi_e = [float(r['bar_hi']) for (tr, r) in use if tr['mana'] == 0.0]
            hi_f = [float(r['bar_hi']) for (tr, r) in use if tr['mana'] == 1.0]
            levels = {'lo_unlit': float(np.median(lo_e)), 'lo_lit': float(np.median(lo_f)),
                      'hi_unlit': float(np.median(hi_e)), 'hi_lit': float(np.median(hi_f))}
        pe, ge, me, ok_digits, n_all = [], [], [], 0, 0
        wrong = []
        marg_ok, marg_bad = [], []
        for tr, r in use:
            n_all += 1
            got = int(r['pop'])
            marg = float(r['pop_margin'])
            if got == tr['heads']:
                ok_digits += 1
                marg_ok.append(marg)
            else:
                wrong.append((tr['heads'], got))
                marg_bad.append(marg)
            pe.append(abs(got - tr['heads']))
            ge.append(abs(float(r['gauge']) - tr['gauge']))
            lo, hi = float(r['bar_lo']), float(r['bar_hi'])
            me.append(abs(fill_from(lo, hi, 200, 56, levels) - tr['mana']))
        out['lossy' if lossy else 'clean'] = {
            'fit': list(params), 'samples': n_all,
            'pop_exact': ok_digits / max(n_all, 1), 'pop_mae': float(np.mean(pe)),
            'pop_wrong_examples': wrong[:12],
            'margin_median_right': float(np.median(marg_ok)) if marg_ok else None,
            'margin_median_wrong': float(np.median(marg_bad)) if marg_bad else None,
            'gauge_mae': float(np.mean(ge)), 'gauge_p95': float(np.percentile(ge, 95)),
            'mana_mae': float(np.mean(me)), 'mana_p95': float(np.percentile(me, 95)),
        }
    out['levels'] = levels
    json.dump(out, open(report, 'w'), indent=1)
    print(json.dumps(out, indent=1))
    return out



# ---------------------------------------------------------------- analysis

# acceptance thresholds, chosen from the self-test (docs/tools/footage-panel.md)
# self-test: every correct read scored >= 0.67 with margin >= 0.012; the
# junk read while the panel fades in at a level start scores 0.30-0.54 with
# margin < 0.01
POP_MIN_SCORE = 0.45
POP_MIN_MARGIN = 0.01


def load_csv(path, levels):
    """Rows with typed fields; mana recomputed from the raw zone means with
    `levels` so a recalibration never needs a re-decode."""
    rows = []
    try:
        rd = list(csv.DictReader(open(path)))
    except Exception:
        return rows
    for r in rd:
        if 't' not in r:
            return []
        o = {'t': float(r['t']), 'panel': float(r['panel'] or 0), 'pop': None, 'conf': 0.0,
             'gauge': None, 'gstate': '', 'mana': None, 'mstate': ''}
        if r.get('pop') not in (None, ''):
            o['pop'] = int(r['pop'])
            o['conf'] = float(r['pop_score'])
            o['margin'] = float(r['pop_margin'])
            o['gauge'] = float(r['gauge'])
            o['gstate'] = r['gauge_state']
            o['mstate'] = r['mana_state']
            lo, hi = float(r['bar_lo']), float(r['bar_hi'])
            o['mana'] = None if r['mana_state'] == 'starved' else fill_from(lo, hi, 200, 56, levels)
        rows.append(o)
    return rows


def smooth_pop(rows, win=9):
    """Valid reads (panel present, score >= POP_MIN_SCORE) -> rolling median
    over `win` samples of the valid reads; returns list aligned to rows."""
    out = [None] * len(rows)
    vals = [(i, r['pop']) for i, r in enumerate(rows)
            if r['pop'] is not None and r['conf'] >= POP_MIN_SCORE
            and r['margin'] >= POP_MIN_MARGIN]
    for k, (i, _) in enumerate(vals):
        w = [v for _, v in vals[max(0, k - win // 2):k + win // 2 + 1]]
        out[i] = int(np.median(w))
    return out


def limit_series(rows, sm):
    """Population limit implied by each frame: the gauge is (heads + 1) / limit
    while below the cap, so limit = (heads + 1) / gauge (None at the cap or
    when either read is missing)."""
    out = []
    for r, p in zip(rows, sm):
        if p is not None and r['gstate'] == 'bar' and r['gauge'] and 0.05 < r['gauge'] < 0.97:
            out.append((p + 1) / r['gauge'])
        else:
            out.append(None)
    return out


def summarise(rows, sm):
    n = len(rows)
    present = [r for r in rows if r['panel'] >= 0.5]
    ok = [x for x in sm if x is not None]
    mana = [r['mana'] for r in rows if r['mana'] is not None]
    starved = sum(1 for r in rows if r['mstate'] == 'starved')
    return {
        'samples': n, 'duration_s': rows[-1]['t'] if rows else 0,
        'panel_fraction': len(present) / max(n, 1),
        'pop_valid_fraction': len(ok) / max(len(present), 1),
        'pop_first': ok[0] if ok else None, 'pop_max': max(ok) if ok else None,
        'pop_last': ok[-1] if ok else None,
        'mana_mean': float(np.mean(mana)) if mana else None,
        'mana_min': float(np.min(mana)) if mana else None,
        'mana_full_fraction': float(np.mean([m > 0.97 for m in mana])) if mana else None,
        'starved_fraction': starved / max(len(present), 1),
        'limit_est_median': (lambda L: float(np.median(L)) if L else None)(
            [x for x in limit_series(rows, sm) if x is not None]),
        'limit_est_first_minute': (lambda L: float(np.median(L)) if L else None)(
            [x for r, x in zip(rows, limit_series(rows, sm))
             if x is not None and r['t'] < 60 + next((q['t'] for q in rows if q['panel'] >= 0.5), 0)]),
        'gauge_red_fraction': float(np.mean([r['gstate'] == 'red' for r in present])) if present else None,
    }


def footage_levels(csv_dir):
    """Bar levels from the footage's own extremes, pooled over every csv: the
    bar is observed both empty (level starts) and pinned full, so the 1st and
    99th percentiles of the raw zone means are its unlit and lit levels as the
    capture pipeline delivers them. Compared against the render-calibrated
    levels in the docs: they disagree by 1-5 grey levels (chroma loss on the
    thin teal lines), i.e. about 2% of fill."""
    lo, hi = [], []
    for f in os.listdir(csv_dir):
        if not (f.startswith('v') and f.endswith('.csv')):
            continue
        try:
            for r in csv.DictReader(open(os.path.join(csv_dir, f))):
                if r.get('bar_lo') not in (None, '') and r.get('mana_state') == 'ok':
                    lo.append(float(r['bar_lo']))
                    hi.append(float(r['bar_hi']))
        except Exception:
            pass
    lo, hi = np.array(lo), np.array(hi)
    lit_lo = float(np.percentile(lo, 99))
    m = lo > 0.97 * lit_lo
    return {'lo_unlit': float(np.percentile(lo, 1)), 'lo_lit': lit_lo,
            'hi_unlit': float(np.percentile(hi, 1)),
            'hi_lit': float(np.percentile(hi[m], 99)) if m.any() else float(np.percentile(hi, 99)),
            'samples': int(len(lo))}


def sheet(csv_dir, levels, out_png, out_json, titles):
    import matplotlib
    matplotlib.use('Agg')
    import matplotlib.pyplot as plt
    files = sorted(f for f in os.listdir(csv_dir) if f.startswith('v') and f.endswith('.csv'))
    cols = 4
    rows_n = (len(files) + cols - 1) // cols
    fig, axs = plt.subplots(rows_n, cols, figsize=(cols * 5.2, rows_n * 2.6), dpi=55)
    axs = np.atleast_2d(axs)
    index = {}
    for k, fn in enumerate(files):
        vid = fn[1:3]
        rows = load_csv(os.path.join(csv_dir, fn), levels)
        ax = axs[k // cols][k % cols]
        title = titles.get(vid, vid)
        if not rows:
            ax.set_title('%s %s: no panel' % (vid, title), fontsize=7)
            index[vid] = {'title': title, 'readable': False}
            continue
        sm = smooth_pop(rows)
        t = np.array([r['t'] for r in rows]) / 60.0
        pop = np.array([np.nan if x is None else x for x in sm], float)
        ax.plot(t, pop, color='tab:green', lw=0.8)
        ax.set_ylim(0, 205)
        ax2 = ax.twinx()
        m = np.array([np.nan if r['mana'] is None else r['mana'] for r in rows])
        ax2.plot(t, m, color='tab:blue', lw=0.5, alpha=0.7)
        ax2.set_ylim(0, 1.05)
        ax.set_title('%s %s' % (vid, title[:42]), fontsize=7)
        ax.tick_params(labelsize=6)
        ax2.tick_params(labelsize=6)
        sm_ = summarise(rows, sm)
        sm_['title'] = title
        sm_['readable'] = sm_['pop_valid_fraction'] > 0.3
        index[vid] = sm_
    for k in range(len(files), rows_n * cols):
        axs[k // cols][k % cols].axis('off')
    fig.suptitle('Let\'s-play footage traces: population (green, left axis, heads read from the '
                 'gauge cell) and charge-bar fill (blue, right axis), vs video minutes',
                 fontsize=10, y=0.998)
    fig.tight_layout(rect=(0, 0, 1, 0.985))
    fig.savefig(out_png)
    json.dump(index, open(out_json, 'w'), indent=1)
    return index



def export_compact(csv_dir, levels, out_dir, step=10.0):
    """gamedata-sized traces: one row per `step` seconds of video (median of
    the accepted pop reads, mean gauge and mana), per video, plus nothing else.
    The 2 fps csvs stay out of the repo (~6 MB for all 47)."""
    os.makedirs(out_dir, exist_ok=True)
    titles = lp_titles()
    for fn in sorted(os.listdir(csv_dir)):
        if not (fn.startswith('v') and fn.endswith('.csv')):
            continue
        rows = load_csv(os.path.join(csv_dir, fn), levels)
        if not rows:
            continue
        sm = smooth_pop(rows)
        lim = limit_series(rows, sm)
        with open(os.path.join(out_dir, 'lp%s.csv' % fn[1:3]), 'w', newline='') as fh:
            w = csv.writer(fh)
            w.writerow(['t_s', 'heads', 'gauge', 'gauge_state', 'mana', 'limit_est'])
            t = 0.0
            while t < rows[-1]['t'] + 1e-6:
                seg = [(r, p, l) for r, p, l in zip(rows, sm, lim) if t <= r['t'] < t + step]
                pops = [p for _, p, _ in seg if p is not None]
                if pops:
                    gs = [r['gauge'] for r, p, _ in seg if p is not None and r['gauge'] is not None]
                    st = [r['gstate'] for r, p, _ in seg if p is not None]
                    ms = [r['mana'] for r, _, _ in seg if r['mana'] is not None]
                    ls = [l for _, _, l in seg if l is not None]
                    w.writerow([int(t), int(np.median(pops)),
                                round(float(np.mean(gs)), 3) if gs else '',
                                max(set(st), key=st.count) if st else '',
                                round(float(np.mean(ms)), 3) if ms else '',
                                round(float(np.median(ls)), 1) if ls else ''])
                t += step


def lp_titles():
    """{'01': 'Tutorial', ...} from oldgamefiles/footage/lp/index.md."""
    out = {}
    path = os.path.join(ROOT, 'oldgamefiles/footage/lp/index.md')
    if not os.path.exists(path):
        return out
    for line in open(path):
        c = [x.strip() for x in line.split('|')]
        if len(c) > 5 and c[1].isdigit():
            out[c[1]] = c[4].replace("Let's Play Populous 3: ", '')
    return out


def main():
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest='cmd', required=True)
    r = sub.add_parser('read')
    r.add_argument('video')
    r.add_argument('out')
    r.add_argument('--fps', type=float, default=2.0)
    r.add_argument('--max-s', type=float, default=None)
    r.add_argument('--levels', default=None, help='json from selftest')
    st = sub.add_parser('selftest')
    st.add_argument('renders')
    st.add_argument('backdrop')
    st.add_argument('work')
    st.add_argument('report')
    st.add_argument('--bitrate', default='1300k')
    sh = sub.add_parser('sheet')
    sh.add_argument('csv_dir')
    sh.add_argument('levels')
    sh.add_argument('out_png')
    sh.add_argument('out_json')
    ex = sub.add_parser('export')
    ex.add_argument('csv_dir')
    ex.add_argument('levels')
    ex.add_argument('out_dir')
    a = ap.parse_args()
    if a.cmd == 'export':
        lv = footage_levels(a.csv_dir) if a.levels == 'footage' else json.load(open(a.levels))['levels']
        export_compact(a.csv_dir, lv, a.out_dir)
        return
    if a.cmd == 'sheet':
        lv = footage_levels(a.csv_dir) if a.levels == 'footage' else json.load(open(a.levels))['levels']
        print('levels', lv)
        sheet(a.csv_dir, lv, a.out_png, a.out_json, lp_titles())
        return
    if a.cmd == 'selftest':
        selftest(a.renders, a.backdrop, a.work, a.report, bitrate=a.bitrate)
        return
    if a.cmd == 'read':
        lv = json.load(open(a.levels)) if a.levels else None
        print(read_video(a.video, a.out, a.fps, lv, max_s=a.max_s))


if __name__ == '__main__':
    main()
