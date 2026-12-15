#!/usr/bin/env python3
"""4x AI-upscaled cursor art for the Ascension edition's `cursor_art` look.

    tools/convert_cursors_hd.py <extracted-game-dir> [out-dir]

OURS (an improvement, docs/ascension/README.md "Cursors"). Every sprite of
data/POINT0-0.DAT (the OS pointer frames, the glyphs and action cursors) plus
hfx0-0 sprite 589 (the red refused slash) is decoded UNTRIMMED, exactly as the
engine blits it, and upscaled 4x with the ESRGAN model "4x-Fatal-Pixels"
(OpenModelDB), run locally through `spandrel` (torch; the M1 GPU via "mps",
else CPU). Output: <out>/cursors_hd/point0_NNN.png (frame NNN, 4x its size),
hfx0_589_refused.png, and cursors_hd.json.

Recipe (colour and silhouette are upscaled separately, because a network that
sees a transparent edge invents halos): pad the frame 4 px with transparent
pixels; colour input = RGB with fully transparent pixels set to black; the
mask = alpha replicated to three channels, upscaled by the same model and cut
at 128 to alpha 0 / 255; crop the padding (x4). The model file (67 MB) is NOT
committed: it is downloaded to ~/.cache/populous/models/ when missing.

A missing torch / spandrel / model download prints a SKIP line and exits 0, so
the asset pipeline never fails on a machine without them.
"""
import json
import os
import sys
import urllib.request

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

MODEL_URL = ("https://objectstorage.us-phoenix-1.oraclecloud.com/n/ax6ygfvpvzka/b/"
             "open-modeldb-files/o/4x-Fatal-Pixels.pth")
MODEL_NAME = "4x-Fatal-Pixels.pth"
SCALE = 4
PAD = 4
HFX_REFUSED = 589


def skip(msg):
    print("convert_cursors_hd: SKIP - %s" % msg)
    return 0


def fetch_model():
    cache = os.environ.get("POP_MODEL_CACHE") or os.path.join(
        os.path.expanduser("~"), ".cache", "populous", "models")
    os.makedirs(cache, exist_ok=True)
    path = os.path.join(cache, MODEL_NAME)
    if not os.path.exists(path):
        print("downloading %s" % MODEL_URL)
        tmp = path + ".part"
        urllib.request.urlretrieve(MODEL_URL, tmp)
        os.replace(tmp, path)
    return path


def main():
    if len(sys.argv) < 2:
        print(__doc__)
        return 2
    game = sys.argv[1]
    out = os.path.abspath(sys.argv[2] if len(sys.argv) > 2 else os.path.join(
        os.path.dirname(os.path.abspath(__file__)), "..", "gamedata"))
    try:
        import numpy as np
        import torch
        from spandrel import ModelLoader
    except Exception as e:  # noqa: BLE001
        return skip("torch / spandrel / numpy unavailable (%s)" % e)
    try:
        model_path = fetch_model()
    except Exception as e:  # noqa: BLE001
        return skip("cannot fetch the model (%s)" % e)

    from popdata import SpriteBank, load_palette, write_png

    dev = "mps" if torch.backends.mps.is_available() else "cpu"
    model = ModelLoader().load_from_file(model_path).model.eval().to(dev)

    def run(rgb):  # uint8 HxWx3 -> uint8 (4H)x(4W)x3
        t = torch.from_numpy(rgb).float().div(255).permute(2, 0, 1)[None].to(dev)
        with torch.no_grad():
            o = model(t).clamp(0, 1)
        return (o[0].permute(1, 2, 0).cpu().numpy() * 255 + 0.5).astype(np.uint8)

    def upscale(w, h, rgba):
        a = np.frombuffer(bytes(rgba), np.uint8).reshape(h, w, 4)
        a = np.pad(a, ((PAD, PAD), (PAD, PAD), (0, 0)))
        alpha = a[:, :, 3]
        col = a[:, :, :3].copy()
        col[alpha == 0] = 0
        up = run(col)
        mask = run(np.repeat(alpha[:, :, None], 3, axis=2))[:, :, 0]
        res = np.dstack([up, np.where(mask >= 128, 255, 0).astype(np.uint8)])
        p = PAD * SCALE
        res = res[p:-p, p:-p]
        res[res[:, :, 3] == 0] = 0
        return np.ascontiguousarray(res)

    data = os.path.join(game, "data")
    pal = load_palette(os.path.join(data, "pal0-0.dat"))
    dest = os.path.join(out, "cursors_hd")
    os.makedirs(dest, exist_ok=True)
    frames = {}

    bank = SpriteBank(os.path.join(data, "POINT0-0.DAT"))
    for i in range(len(bank)):
        w, h, rgba = bank.to_rgba(i, pal)
        if not (w and h) or not any(rgba[3::4]):
            continue
        r = upscale(w, h, rgba)
        name = "point0_%03d.png" % i
        write_png(os.path.join(dest, name), w * SCALE, h * SCALE, r.tobytes())
        frames[str(i)] = {"file": name, "size": [w, h]}

    refused = None
    for n in os.listdir(data):
        if n.lower() == "hfx0-0.dat":
            hfx = SpriteBank(os.path.join(data, n))
            w, h, rgba = hfx.to_rgba(HFX_REFUSED, pal)
            r = upscale(w, h, rgba)
            write_png(os.path.join(dest, "hfx0_589_refused.png"), w * SCALE, h * SCALE, r.tobytes())
            refused = {"file": "hfx0_589_refused.png", "size": [w, h]}
    with open(os.path.join(out, "cursors_hd.json"), "w") as f:
        json.dump({
            "source": "POINT0-0.DAT + hfx0-0 589",
            "scale": SCALE,
            "model": "4x-Fatal-Pixels (OpenModelDB ESRGAN)",
            "dir": "cursors_hd/",
            "frames": frames,
            "refused": refused,
        }, f, indent=1, sort_keys=True)
    print("cursors_hd: %d frames + refused slash, %dx" % (len(frames), SCALE))
    return 0


if __name__ == "__main__":
    sys.exit(main())
