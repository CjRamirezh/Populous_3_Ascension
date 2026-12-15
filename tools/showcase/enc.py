#!/usr/bin/env python3
"""Encode showcase clips (mp4 + gif) from raw F10 recordings.

  enc.py sbs OUT_BASE LEFT.mp4 RIGHT.mp4 [--crop W:H:X:Y] [--ss S] [--t T]
  enc.py solo OUT_BASE IN.mp4 --label "Ascension only" [--crop ..] [--ss ..] [--t ..]
  enc.py flip OUT_BASE IN.mp4 --labels "Faithful:0,Ascension:4.5" [--crop ..]

Halves are normalised to a constant 15 fps (the recorder is VFR), cropped,
scaled, labelled with a Pillow-drawn PNG (this ffmpeg has no drawtext) and
written as H.264 yuv420p (crf 23, faststart) plus a 12 fps GIF (palettegen
stats_mode=diff + bayer paletteuse, 960 px wide).
"""
import argparse, subprocess, os, tempfile, sys
from PIL import Image, ImageDraw, ImageFont

FONTS = ["/System/Library/Fonts/Helvetica.ttc", "/System/Library/Fonts/Supplemental/Arial Bold.ttf",
         "/Library/Fonts/Arial.ttf"]

def label_png(text, path, h):
    f = None
    for p in FONTS:
        if os.path.exists(p):
            f = ImageFont.truetype(p, h); break
    f = f or ImageFont.load_default()
    tmp = Image.new("RGBA", (10, 10)); d = ImageDraw.Draw(tmp)
    x0, y0, x1, y1 = d.textbbox((0, 0), text, font=f)
    pw, ph = (x1 - x0) + h, (y1 - y0) + h
    im = Image.new("RGBA", (pw, ph), (0, 0, 0, 0)); d = ImageDraw.Draw(im)
    d.rounded_rectangle((0, 0, pw - 1, ph - 1), radius=h // 3, fill=(0, 0, 0, 150))
    d.text((h // 2 - x0, h // 2 - y0), text, font=f, fill=(255, 255, 255, 255))
    im.save(path)

def run(cmd):
    r = subprocess.run(cmd, capture_output=True, text=True)
    if r.returncode:
        print(r.stderr[-2000:]); sys.exit(1)

def gif(mp4, out, w=960):
    pal = out + ".pal.png"
    run(["ffmpeg", "-v", "error", "-y", "-i", mp4, "-vf", f"fps=12,scale={w}:-1:flags=lanczos,palettegen=stats_mode=diff", pal])
    run(["ffmpeg", "-v", "error", "-y", "-i", mp4, "-i", pal, "-lavfi",
         f"fps=12,scale={w}:-1:flags=lanczos[x];[x][1:v]paletteuse=dither=bayer:bayer_scale=4:diff_mode=rectangle", out])
    os.remove(pal)
    mb = os.path.getsize(out) / 1e6
    if mb > 9.8 and w > 640:
        nw = 800 if w > 800 else 640
        print(f"gif {mb:.1f} MB, re-making at {nw} px"); gif(mp4, out, nw)

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("mode"); ap.add_argument("out"); ap.add_argument("inputs", nargs="+")
    ap.add_argument("--crop", default="1280:692:0:0")
    ap.add_argument("--ss", type=float, default=0.0)
    ap.add_argument("--ssr", type=float, default=None, help="sbs: start of the RIGHT (Ascension) half when it differs from --ss, to line the cast up")
    ap.add_argument("--t", type=float, default=9.5)
    ap.add_argument("--lscale", type=float, default=1.0, help="sbs: slow the LEFT (Faithful) half by this factor, to line spell lifetimes up by game progress (the Ascension look runs fewer turns a second)")
    ap.add_argument("--label", default="")
    ap.add_argument("--speed", default="1", help="time-lapse factor (e.g. 5 = 5x faster); sbs also takes a comma list, one per pair")
    ap.add_argument("--tag", default="", help="small extra label under the edition names (e.g. time-lapse)")
    ap.add_argument("--cat", nargs="*", default=[], help="sbs: further LEFT RIGHT pairs appended in time order")
    ap.add_argument("--labels", default="")
    ap.add_argument("--nogif", action="store_true", help="skip the (large) GIF; the README GIFs come from readme_gifs.sh")
    ap.add_argument("--crf", default="23")
    ap.add_argument("--hw", type=int, default=640, help="sbs: width of each half in pixels")
    a = ap.parse_args()
    cw, ch, cx, cy = [int(v) for v in a.crop.split(":")]
    tmp = tempfile.mkdtemp(prefix="enc", dir=os.environ.get("ENC_TMP"))
    speeds = [float(v) for v in a.speed.split(",")]
    def pre_for(k):
        v = speeds[k] if k < len(speeds) else speeds[-1]
        sp = f"setpts=PTS/{v}," if v != 1.0 else ""
        return f"crop={cw}:{ch}:{cx}:{cy},{sp}fps=15"
    pre = pre_for(0)
    mp4 = a.out + ".mp4"
    if a.mode == "sbs":
        hw = a.hw; hh = int(round(ch * hw / cw / 2)) * 2
        lab = []
        for i, t in enumerate(["Faithful", "Ascension"] + ([a.tag] if a.tag else [])):
            p = f"{tmp}/l{i}.png"; label_png(t, p, 22 if i < 2 else 16); lab.append(p)
        vids = a.inputs + a.cat                      # LEFT RIGHT [LEFT RIGHT ...]
        n = len(vids) // 2
        ins = []; fc = ""
        for k, v in enumerate(vids):
            right = k % 2 == 1
            ins += ["-ss", str(a.ssr if (a.ssr is not None and right) else a.ss), "-t", str(a.t if right else a.t / a.lscale), "-i", v]
        for k in range(n):
            pre = pre_for(k)
            lpre = pre.replace(f"fps=15", f"setpts=PTS*{a.lscale},fps=15") if a.lscale != 1.0 else pre
            fc += (f"[{2*k}:v]{lpre},scale={hw}:{hh}:flags=lanczos[a{k}];"
                   f"[{2*k+1}:v]{pre},scale={hw}:{hh}:flags=lanczos[b{k}];[a{k}][b{k}]hstack[s{k}];")
        if n > 1:
            fc += "".join(f"[s{k}]" for k in range(n)) + f"concat=n={n}:v=1:a=0[s];"
        else:
            fc += "[s0]null[s];"
        for i, p in enumerate(lab):
            ins += ["-i", p]
        fc += f"[s][{len(vids)}:v]overlay=12:12[s2];[s2][{len(vids)+1}:v]overlay={hw}+12:12"
        if a.tag:
            fc += f"[s3];[s3][{len(vids)+2}:v]overlay=12:{hh}-40"
        fc += ",format=yuv420p"
        cmd = ["ffmpeg", "-v", "error", "-y"] + ins + ["-filter_complex", fc, "-an", "-c:v", "libx264",
               "-crf", a.crf, "-preset", "slow", "-movflags", "+faststart", mp4]
    elif a.mode == "solo":
        w = 1280; h = int(round(ch * w / cw / 2)) * 2
        p = f"{tmp}/l.png"; label_png(a.label, p, 26)
        fc = f"[0:v]{pre},scale={w}:{h}:flags=lanczos[a];[a][1:v]overlay=16:16,format=yuv420p"
        cmd = ["ffmpeg", "-v", "error", "-y", "-ss", str(a.ss), "-t", str(a.t), "-i", a.inputs[0], "-i", p,
               "-filter_complex", fc, "-an", "-c:v", "libx264", "-crf", a.crf, "-preset", "slow",
               "-movflags", "+faststart", mp4]
    else:  # flip: labels "Name:start_sec,Name:start_sec"
        w = 1280; h = int(round(ch * w / cw / 2)) * 2
        segs = []
        for item in a.labels.split(","):
            n, s = item.rsplit(":", 1); segs.append((n, float(s)))
        inputs = ["-ss", str(a.ss), "-t", str(a.t), "-i", a.inputs[0]]
        fc = f"[0:v]{pre},scale={w}:{h}:flags=lanczos[v0]"
        cur = "v0"
        for i, (n, s) in enumerate(segs):
            p = f"{tmp}/l{i}.png"; label_png(n, p, 28); inputs += ["-i", p]
            end = segs[i + 1][1] if i + 1 < len(segs) else 999
            nxt = f"v{i+1}"
            fc += f";[{cur}][{i+1}:v]overlay=16:16:enable='between(t,{s},{end})'[{nxt}]"
            cur = nxt
        fc += f";[{cur}]format=yuv420p"
        cmd = ["ffmpeg", "-v", "error", "-y"] + inputs + ["-filter_complex", fc, "-an", "-c:v", "libx264",
               "-crf", a.crf, "-preset", "slow", "-movflags", "+faststart", mp4]
    run(cmd)
    if not a.nogif:
        gif(mp4, a.out + ".gif")
    print(f"{mp4} {os.path.getsize(mp4)/1e6:.1f} MB")
    for f in os.listdir(tmp): os.remove(f"{tmp}/{f}")
    os.rmdir(tmp)

main()
