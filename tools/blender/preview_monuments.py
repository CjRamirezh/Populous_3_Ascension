#!/usr/bin/env python3
"""Stitch make_monuments_ascension.py's previews: per model, a row of
original | Ascension pairs at 0/90/180/270 degrees, and a row of the Ascension
model in every morph keyframe pose.

    python3 tools/blender/preview_monuments.py <dir> obj082 obj190
"""
import glob
import os
import sys

from PIL import Image, ImageDraw


def main(d, names):
    for n in names:
        pairs = []
        for y in (0, 90, 180, 270):
            a = Image.open(os.path.join(d, "%s_%03d_ref.png" % (n, y))).convert("RGB")
            b = Image.open(os.path.join(d, "%s_%03d_asc.png" % (n, y))).convert("RGB")
            pairs += [a, b]
        w, h = pairs[0].size
        out = Image.new("RGB", (w * len(pairs), h + 18), (20, 20, 20))
        for k, im in enumerate(pairs):
            out.paste(im, (k * w, 18))
        ImageDraw.Draw(out).text((4, 3), "%s: original | Ascension at 0 / 90 / 180 / 270 deg" % n,
                                 fill=(255, 255, 255))
        out.save(os.path.join(d, "%s_compare.png" % n))
        poses = sorted(glob.glob(os.path.join(d, "%s_pose_*.png" % n)))
        if poses:
            ims = [Image.open(p).convert("RGB") for p in poses]
            out = Image.new("RGB", (ims[0].width * len(ims), ims[0].height + 18), (20, 20, 20))
            for k, im in enumerate(ims):
                out.paste(im, (k * im.width, 18))
            ImageDraw.Draw(out).text((4, 3), "%s Ascension poses: %s" % (
                n, ", ".join(os.path.basename(p)[len(n) + 6:-4] for p in poses)), fill=(255, 255, 255))
            out.save(os.path.join(d, "%s_poses.png" % n))


if __name__ == "__main__":
    main(sys.argv[1], sys.argv[2:])
