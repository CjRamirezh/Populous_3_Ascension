#!/usr/bin/env python3
"""Tests for tools/convert_fmv.py's frame rate (EA TQI is 25 fps whatever
ffprobe's r_frame_rate says; ffprobe 6.1.1 reports these streams as 15/1).

    python3 tools/test_convert_fmv.py

Self-contained: the vectors are ffprobe stream dicts built here.
"""
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import convert_fmv as cf  # noqa: E402

checks = [0]


def eq(a, b, what):
    checks[0] += 1
    if a != b:
        print("FAIL %s: %r != %r" % (what, a, b))
        sys.exit(1)


# EA TQI: 25 fps regardless of what this ffmpeg build reports
eq(cf.frame_rate({"codec_name": "tqi", "r_frame_rate": "15/1"}), 25.0,
   "tqi reported at 15/1 (ffprobe 6.1.1) is 25 fps")
eq(cf.frame_rate({"codec_name": "tqi", "r_frame_rate": "25/1"}), 25.0,
   "tqi reported at 25/1 (newer ffprobe) is 25 fps")
eq(cf.frame_rate({"codec_name": "eatqi", "r_frame_rate": "15/1"}), 25.0,
   "the decoder name eatqi counts as TQI too")
# BLOGO.TGQ: 188 frames must last as long as its 7.52 s of audio
eq(round(188 / cf.frame_rate({"codec_name": "tqi", "r_frame_rate": "15/1"}), 2), 7.52,
   "188 TQI frames last 7.52 s, the length of BLOGO's audio")
# any other codec keeps ffprobe's rate
eq(cf.frame_rate({"codec_name": "h264", "r_frame_rate": "30000/1001"}), 30000 / 1001,
   "other codecs keep r_frame_rate")
eq(cf.frame_rate({"codec_name": "theora", "r_frame_rate": "15/1"}), 15.0,
   "a 15 fps non-TQI stream stays 15")

print("test_convert_fmv: %d passed, 0 failed" % checks[0])
