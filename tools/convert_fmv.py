#!/usr/bin/env python3
"""Convert the FMV clips (boot logo, loss mask, outro) into something Godot can play.

    tools/convert_fmv.py <extracted-game-dir> <gamedata-dir>

The original plays FMV\\blogo.tgq at boot (D3D 0x4a51ca -> 0x523170 -> the EA
player 0x49cc80; docs/engine/decodes/clocks.md section 5.5), and the same player
at the end of a level: FMV\\pop3mask.tgq when a level is LOST and FMV\\outro.tgq
when level 24 is WON (the planet chooser FUN_00412960, 0x412cf6 / 0x4129c3;
docs/formats/victory-and-endgame.md F.7). The files are EA TQI video (320x352)
with EA ADPCM stereo audio (22050 Hz). Godot plays only Ogg Theora and this
machine's ffmpeg has no Theora encoder, so each movie is split into the two
things the engine's own player works with anyway, a frame sequence and a sound:

  gamedata/fmv/<name>/f0001.<ext>  one frame per file (blogo: lossless PNG,
                                   exactly what ffmpeg's eatqi decoder produces;
                                   pop3mask / outro: JPEG q2 - the outro alone
                                   is 2094 frames, ~300 MB as PNG)
  gamedata/fmv/<name>/<name>.wav   16-bit stereo PCM, 22050 Hz
  gamedata/fmv/fmv.json            fps, frame count, size, audio rate, frame
                                   pattern and the provenance of each number

ui/IntroFmv.gd plays them. `blogojap.tgq` (the Japanese build's logo,
language 0xb) is not in this install, so there is nothing to convert for it.

Needs ffmpeg and ffprobe on PATH. Output is deterministic for a given ffmpeg.
"""
import json
import os
import shutil
import subprocess
import sys

# (name, source, frame format, how the original plays it)
CLIPS = [
    ("blogo", "Fmv/BLOGO.TGQ", "png",
     "played at boot by D3D 0x4a51ca via 0x523170 / 0x49cc80"),
    ("pop3mask", "Fmv/POP3MASK.TGQ", "jpg",
     "played by the planet chooser FUN_00412960 (param 0, level LOST) at "
     "0x412cf6 through the same player 0x49cc80 "
     "(docs/formats/victory-and-endgame.md F.7)"),
    ("outro", "Fmv/OUTRO.TGQ", "jpg",
     "played by the planet chooser FUN_00412960 when the level just WON is "
     "24 (0x4129c3) through the same player 0x49cc80 "
     "(docs/formats/victory-and-endgame.md F.7)"),
]


def _find(root, rel):
    cur = root
    for part in rel.replace("\\", "/").split("/"):
        hit = [n for n in os.listdir(cur) if n.lower() == part.lower()]
        if not hit:
            return None
        cur = os.path.join(cur, hit[0])
    return cur


# EA TQI in these .tgq files runs at 25 fps: each movie's audio lasts frames / 25
# seconds (BLOGO: 188 frames, 7.52 s; POP3MASK: 300 frames, 11.93 s; OUTRO: 2094
# frames, 85.68 s), and convert_media.py already treats the same streams as 25.
# ffprobe's r_frame_rate for them depends on the ffmpeg version: Ubuntu 24.04's
# 6.1.1 reports 15/1, which made every FMV play 1.67x slow against its audio.
TQI_FPS = 25.0


def frame_rate(video_stream):
    """The movie's frame rate: fixed for EA TQI, ffprobe's r_frame_rate otherwise."""
    if video_stream.get("codec_name") in ("tqi", "eatqi"):
        return TQI_FPS
    num, den = (int(x) for x in video_stream["r_frame_rate"].split("/"))
    return num / den


def probe(path):
    out = subprocess.check_output(
        ["ffprobe", "-v", "error", "-show_streams", "-of", "json", path])
    info = {}
    for s in json.loads(out)["streams"]:
        info[s["codec_type"]] = s
    return info


def convert(game, out, name, rel, ext, how):
    src = _find(game, rel)
    if src is None:
        print("fmv: %s not found, nothing converted" % rel)
        return None
    info = probe(src)
    v, a = info["video"], info["audio"]
    fps = frame_rate(v)
    dst = os.path.join(out, "fmv", name)
    shutil.rmtree(dst, ignore_errors=True)
    os.makedirs(dst)
    qual = [] if ext == "png" else ["-q:v", "2"]
    subprocess.check_call(
        ["ffmpeg", "-v", "error", "-y", "-i", src, "-fps_mode", "passthrough",
         "-an"] + qual + [os.path.join(dst, "f%04d." + ext)])
    subprocess.check_call(
        ["ffmpeg", "-v", "error", "-y", "-i", src, "-vn", "-c:a", "pcm_s16le",
         os.path.join(dst, name + ".wav")])
    frames = sorted(f for f in os.listdir(dst) if f.endswith("." + ext))
    print("fmv: %s -> %d frames %dx%d @ %g fps + wav" % (
        name, len(frames), v["width"], v["height"], fps))
    return {
        "source": "%s (EA TQI video + EA ADPCM audio), %s" % (rel, how),
        "fps": fps,
        "frames": len(frames),
        "width": int(v["width"]),
        "height": int(v["height"]),
        "audio_rate": int(a["sample_rate"]),
        "audio_channels": int(a["channels"]),
        "frame_pattern": "fmv/%s/f%%04d.%s" % (name, ext),
        "audio": "fmv/%s/%s.wav" % (name, name),
        "skip": "any key press or mouse-button press (0x49cc10 / 0x49cc30); releases do not",
        "placement_in_640x480": "stretched to the full frame (docs/formats/media.md, aspect "
                                "trap) - INFERRED; the EA player library (0x57ae00) "
                                "does the real placement and was not read",
    }


def main(game, out):
    meta = {}
    for name, rel, ext, how in CLIPS:
        m = convert(game, out, name, rel, ext, how)
        if m is not None:
            meta[name] = m
    if not meta:
        return
    with open(os.path.join(out, "fmv", "fmv.json"), "w") as f:
        json.dump(meta, f, indent=1, sort_keys=True)
        f.write("\n")


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    main(sys.argv[1], sys.argv[2])
