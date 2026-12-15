#!/usr/bin/env python3
"""Pin the VCONFIG0.DAT camera decode (docs: tools/convert_camera.py header).

Anchors come from the exe trace (D3DPopTB.exe 0x417000/0x479f37, witnessed
in D3DPopTBUW.exe) and were verified against raw bytes before this test
existed. If the converter's field map drifts, these fail loudly.
"""
import json
import os
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

_ran = [0]
_fails = []


def check(cond, msg):
    _ran[0] += 1
    if not cond:
        _fails.append(msg)
        print("  FAIL:", msg)


def main():
    path = os.path.join(ROOT, "gamedata", "camera.json")
    if not os.path.exists(path):
        print("  skip: gamedata/camera.json not converted")
        return 0
    doc = json.load(open(path))
    modes = doc["modes"]
    check(len(modes) == 10, "10 resolution modes")
    check(all(len(m) == 5 for m in modes), "5 views per mode")

    # The slant distance is 6500 in every record — the eye orbits the focus
    # at constant range; zoom changes pitch and focal length only.
    check(all(v["slant_dist"] == 6500 for m in modes for v in m),
          "slant distance 6500 in all 50 records")
    check(all(v["shift"] == 11 for m in modes for v in m),
          "projection shift 11 everywhere")

    # Pitch anchors: the default view exists in every mode; mode 0 holds the
    # full zoom ladder. 2048 = full turn; 1536 = straight down.
    for i, m in enumerate(modes):
        check(any(v["pitch_raw"] == 1932 for v in m),
              "default pitch 1932 present in mode %d" % i)
    m0 = modes[0]
    check([v["pitch_raw"] for v in m0] == [1932, 1932, 1732, 1988, 1536],
          "mode 0 stores views as [default, twin, out, in, overhead]")
    check([v["horizon_row"] for v in m0] == [195, 222, 0, 343, 222],
          "mode 0 horizon rows 195/222/0/343/222")
    check(m0[0]["curvature_k"] == 46000 and m0[2]["curvature_k"] == 0,
          "curvature: 46000 default, 0 zoomed out")
    check(abs(m0[0]["f_px"] - 1274.6) < 0.1, "default focal length 1274.6 px")
    check(m0[0]["ref_w"] == 640 and m0[0]["ref_h"] == 480,
          "mode 0 reference resolution 640x480")
    check(abs(m0[0]["tilt_deg"] - 20.39) < 0.01,
          "default tilt 20.39 degrees below horizontal")
    check(m0[4]["tilt_deg"] == 90.0, "overhead view is straight down")
    check(m0[4]["centre_y_px"] == -16, "overhead centre offset is signed -16")

    print()
    if _fails:
        print("%d checks, %d FAILED" % (_ran[0], len(_fails)))
        return 1
    print("%d checks passed" % _ran[0])
    return 0


if __name__ == "__main__":
    sys.exit(main())
