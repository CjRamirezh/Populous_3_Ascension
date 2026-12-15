#!/usr/bin/env python3
"""Convert the FMV cinematics and the ambient drone music bed.

    tools/convert_media.py <extracted-game-dir> [out-dir] [--full-video]

Needs ffmpeg on PATH. Without it this script prints what it would have done and
exits 0, so convert_assets.sh does not fail on a machine that lacks it.

1. Fmv/*.TGQ — Electronic Arts 'SCHl' container: EA TQI video (ffmpeg decoder
   `eatqi`, 25 fps) + EA ADPCM audio (`adpcm_ea`, 22050 Hz stereo). ffmpeg
   demuxes them out of the box. Frames are 320x352 (320x240 for Trailer.tgq),
   which is NOT square-pixel — the game plays FMV full-screen at 640x480, so
   everything is scaled to 640x480 or people come out vertically stretched.

2. Sound/PopDrones22.SDT — the five entries with flag bit 0x20 are MPEG-2 Audio
   Layer II, 112 kbit/s, 22050 Hz, joint stereo. NOT ADPCM: the old "blocked
   IMA" hypothesis in docs/formats/sdt-audio.md was wrong. Godot imports .ogg
   and .mp3 but not .mp2, so they are re-encoded.

Writes into gamedata/media/:
  fmv/<name>.png       a representative still from each cinematic, 640x480
  fmv/<name>.webm      full transcode, only with --full-video (slow, ~100 MB)
  drones/<name>.mp3    the ambient music bed, ~25 minutes across 5 files
  media.json           manifest with durations
"""
import json
import os
import shutil
import struct
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

# MPEG audio frame tables — enough to walk the drone bitstreams and confirm
# they really are MP2 before handing anything to ffmpeg.
BR_LSF = [0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160]
BR_V1_L2 = [0, 32, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320, 384]
SR_TAB = {0: (44100, 22050, 11025), 1: (48000, 24000, 12000), 2: (32000, 16000, 8000)}
DRONE_FLAG = 0x20


def mpeg_frame(b):
    """(length, bitrate, srate, layer, version, channel_mode) or None."""
    if len(b) < 4 or b[0] != 0xFF or (b[1] & 0xE0) != 0xE0:
        return None
    ver = (b[1] >> 3) & 3           # 3 = MPEG-1, 2 = MPEG-2 LSF, 0 = MPEG-2.5
    layer = 4 - ((b[1] >> 1) & 3)
    bri, sri, pad = (b[2] >> 4) & 15, (b[2] >> 2) & 3, (b[2] >> 1) & 1
    if ver == 1 or layer == 4 or bri in (0, 15) or sri == 3:
        return None
    srate = SR_TAB[sri][{3: 0, 2: 1, 0: 2}[ver]]
    bitrate = (BR_V1_L2 if ver == 3 else BR_LSF)[bri] * 1000
    if layer == 1:
        flen = (12 * bitrate // srate + pad) * 4
    else:
        spf = 1152 if (layer == 2 or ver == 3) else 576
        flen = spf // 8 * bitrate // srate + pad
    return flen, bitrate, srate, layer, ver, (b[3] >> 6) & 3


def main():
    argv = [a for a in sys.argv[1:] if not a.startswith("--")]
    full_video = "--full-video" in sys.argv
    if not argv:
        print(__doc__)
        return 2
    game = argv[0]
    out = argv[1] if len(argv) > 1 else os.path.join(
        os.path.dirname(os.path.abspath(__file__)), "..", "gamedata")
    dest = os.path.join(os.path.abspath(out), "media")

    if not shutil.which("ffmpeg"):
        print("ffmpeg not on PATH — skipping media conversion.")
        print("  brew install ffmpeg, then rerun tools/convert_media.py")
        return 0
    os.makedirs(dest, exist_ok=True)

    manifest = {"fmv": {}, "drones": {}}
    _fmv(game, dest, manifest, full_video)
    _drones(game, dest, manifest)

    with open(os.path.join(dest, "media.json"), "w") as f:
        json.dump(manifest, f, indent=1)
    print("manifest: %s" % os.path.join(dest, "media.json"))
    return 0


def _fmv(game, dest, manifest, full_video):
    src_dir = None
    for e in os.listdir(game):
        if e.lower() == "fmv":
            src_dir = os.path.join(game, e)
    if not src_dir:
        print("no Fmv/ directory — skipping cinematics")
        return
    d = os.path.join(dest, "fmv")
    os.makedirs(d, exist_ok=True)
    for src in sorted(os.listdir(src_dir)):
        path = os.path.join(src_dir, src)
        name = os.path.splitext(src)[0]
        info = subprocess.run(
            ["ffprobe", "-v", "error", "-select_streams", "v",
             "-show_entries", "stream=width,height,nb_read_frames",
             "-count_frames", "-of", "csv=p=0", path],
            capture_output=True, text=True).stdout.strip()
        if not info:
            print("%-10s ffprobe found no video stream, skipping" % name)
            continue
        parts = info.split(",")
        w, h, nf = parts[0], parts[1], parts[2]
        secs = int(nf) / 25.0
        png = os.path.join(d, name + ".png")
        subprocess.run(["ffmpeg", "-v", "error", "-y", "-ss", "%.2f" % (secs * 0.4),
                        "-i", path, "-frames:v", "1", "-vf", "scale=640:480", png],
                       check=False)
        manifest["fmv"][name] = {"source": "Fmv/" + src, "native": [int(w), int(h)],
                                 "frames": int(nf), "fps": 25, "seconds": secs,
                                 "present": "scale to 640x480 (non-square pixels)"}
        print("%-10s %sx%s %s frames %6.1fs -> %s" % (name, w, h, nf, secs,
                                                      os.path.basename(png)))
        if full_video:
            subprocess.run(["ffmpeg", "-v", "error", "-y", "-i", path,
                            "-c:v", "libvpx-vp9", "-crf", "32", "-b:v", "0",
                            "-vf", "scale=640:480", "-c:a", "libopus",
                            os.path.join(d, name + ".webm")], check=False)
            manifest["fmv"][name]["video"] = "fmv/%s.webm" % name


def _drones(game, dest, manifest):
    sdt = None
    for root in (game,):
        for e in os.listdir(root):
            if e.lower() == "sound":
                p = os.path.join(root, e, "PopDrones22.SDT")
                if os.path.exists(p):
                    sdt = p
    if not sdt:
        print("no Sound/PopDrones22.SDT — skipping drones")
        return
    d = os.path.join(dest, "drones")
    os.makedirs(d, exist_ok=True)
    data = open(sdt, "rb").read()
    n = struct.unpack_from("<I", data, 0)[0]
    seen = set()
    for o in struct.unpack_from("<%dI" % n, data, 4):
        if o + 40 > len(data) or o in seen:
            continue
        seen.add(o)
        hdr_sz, size = struct.unpack_from("<II", data, o)
        # For these entries the name is only 8 bytes; +0x10 and +0x14 carry
        # unidentified values, and +0x20 is the decoded PCM size in bytes.
        name = data[o + 8:o + 16].split(b"\0")[0].decode("latin1", "replace")
        flags = data[o + 27]
        pcm_bytes = struct.unpack_from("<I", data, o + 32)[0]
        if not (flags & DRONE_FLAG):
            continue
        payload = data[o + hdr_sz:o + hdr_sz + size]
        p, nfr, last = 0, 0, None
        while p + 4 <= len(payload):
            f = mpeg_frame(payload[p:p + 4])
            if f is None:
                break
            last = f
            p += f[0]
            nfr += 1
        if last is None:
            print("%-8s flag 0x%02x but no MPEG frame at payload start — SKIPPED"
                  % (name, flags), file=sys.stderr)
            continue
        mp2 = os.path.join(d, name + ".mp2")
        with open(mp2, "wb") as f:
            f.write(payload)
        mp3 = os.path.join(d, name + ".mp3")
        rc = subprocess.run(["ffmpeg", "-v", "error", "-y", "-i", mp2,
                             "-c:a", "libmp3lame", "-q:a", "4", mp3],
                            check=False).returncode
        os.remove(mp2)
        if rc != 0:
            print("%-8s ffmpeg re-encode failed" % name, file=sys.stderr)
            continue
        flen, bitrate, srate, layer, ver, cm = last
        secs = pcm_bytes / (srate * 2 * 2)
        manifest["drones"][name] = {
            "source": "Sound/PopDrones22.SDT", "file": "drones/%s.mp3" % name,
            "codec_in": "MPEG-%s Layer %d %dkbps %dHz %s"
                        % ("1" if ver == 3 else "2 LSF", layer, bitrate // 1000,
                           srate, ["stereo", "joint", "dual", "mono"][cm]),
            "frames": nfr, "trailing_bytes": len(payload) - p, "seconds": secs}
        print("%-8s %d MPEG frames, %d trailing | Layer %d %dkbps %dHz %s | %.1fs"
              % (name, nfr, len(payload) - p, layer, bitrate // 1000, srate,
                 ["stereo", "joint", "dual", "mono"][cm], secs))


if __name__ == "__main__":
    sys.exit(main())
