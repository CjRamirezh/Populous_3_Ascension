#!/usr/bin/env python3
"""convert_fmv.frame_rate: EA TQI is 25 fps whatever ffprobe guesses."""
import os, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import convert_fmv as F

fails = 0
def eq(got, want, what):
    global fails
    if got != want:
        fails += 1
        print("FAIL: %s (got %r, expected %r)" % (what, got, want))

eq(F.frame_rate({"codec_name": "eatqi", "r_frame_rate": "15/1"}), 25.0, "TQI from ffprobe 6.1 (15/1)")
eq(F.frame_rate({"codec_name": "eatqi", "r_frame_rate": "25/1"}), 25.0, "TQI from a newer ffprobe")
eq(F.frame_rate({"codec_name": "h264", "r_frame_rate": "30000/1001"}), 30000 / 1001, "other codecs keep the probe")
print("convert_fmv: %d failed" % fails)
sys.exit(1 if fails else 0)
