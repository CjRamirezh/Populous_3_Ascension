#!/usr/bin/env python3
"""VERIFICATION ORACLE: the engine's own projector, so our camera can be
checked against arithmetic instead of against eyeballed footage (rule 7).

    python3 tools/camera_oracle.py

Emulates popTB.exe FUN_0046ea30 (Ghidra-decompiled) in integer math and
prints engine-vs-ours screen coordinates for sample world points, plus the
sea-horizon row. Anchor: matrix rows for pitch_raw 1932 must come out as
row1 = (0, 15357, 5708), row2 = (0, -5708, 15357) — straight from the
binary. Measured 2026-08-02: agreement is sub-pixel on every sample, and a
real 640x480 render puts the sea horizon at 33.1% against this model's
32.9%.

Originally: exact emulation of popTB.exe's projector (FUN_0046ea30, decompiled via
Ghidra) vs our Godot camera. Integer math throughout, as the engine does it."""
import math, struct

# --- VCONFIG mode 0 view 0 (640x480 default view) ---
K, RADIUS, ZOOM, D, SHIFT = 46000, 50, 40786, 6500, 11
PITCH_RAW, REF_W, REF_H, CY_OFF = 1932, 640, 480, 16
def s32(v): return ((v + 2**31) % 2**32) - 2**31

def matrix(yaw_raw, pitch_raw):
    """0x47f480: identity 0x4000, rotate about Y by yaw, then about X' by -pitch."""
    a_y = yaw_raw / 2048.0 * 2*math.pi
    a_p = (2048 - pitch_raw) / 2048.0 * 2*math.pi   # tilt below horizontal
    cy, sy = math.cos(a_y), math.sin(a_y)
    cp, sp = math.cos(a_p), math.sin(a_p)
    # rows after RotY then RotX'
    # M = Rx(tilt) . Ry(yaw). Anchor from the binary: pitch_raw 1932 gives
    # row1 = (0, 15357, 5708), row2 = (0, -5708, 15357).
    m = [[ round(0x4000*cy), 0, round(0x4000*sy)],
         [ round(-0x4000*sp*sy), round(0x4000*cp), round(0x4000*sp*cy)],
         [ round(-0x4000*cp*sy), round(-0x4000*sp), round(0x4000*cp*cy)]]
    return m

def project(m, x, y, z, cx, cy_px):
    """The decompiled projector, instruction for instruction."""
    xp = s32(x*m[0][0] + z*m[0][2]) >> 14
    yp = s32(y*m[1][1] + x*m[1][0] + z*m[1][2]) >> 14
    zp = s32(y*m[2][1] + x*m[2][0] + z*m[2][2]) >> 14
    drop = ((zp*2*zp*2 + xp*2*xp*2) * K) >> 32
    yp -= drop
    if D + zp < 1: return None
    recip = (1 << (SHIFT + 16)) // (D + zp)
    sx = (((ZOOM * xp) >> 16) * recip) >> 16
    sy = (((yp * ZOOM) >> 16) * recip) >> 16
    return cx + sx, cy_px - sy

# Our Godot camera, same view, projected analytically.
def godot(cells_along, cells_right, alt_cells, w, h, f_px, centre_frac, tilt):
    slant = D/256.0
    eye = (0.0, slant*math.sin(tilt), -slant*math.cos(tilt))   # focus at origin
    fwd = (0.0, -math.sin(tilt), math.cos(tilt))
    right, up = (1.0,0,0), (0.0, math.cos(tilt), math.sin(tilt))
    k = K / 2**22
    # our view-frame drop, subtracted along view-up
    zv = math.cos(tilt)*cells_along - math.sin(tilt)*alt_cells
    drop = k*(cells_right**2 + zv**2)
    p = (cells_right - drop*math.sin(tilt)*0.0,
         alt_cells - drop*math.cos(tilt),
         cells_along - drop*math.sin(tilt)*1.0)
    v = (p[0]-eye[0], p[1]-eye[1], p[2]-eye[2])
    vx = v[0]*right[0]+v[1]*right[1]+v[2]*right[2]
    vy = v[0]*up[0]+v[1]*up[1]+v[2]*up[2]
    vz = v[0]*fwd[0]+v[1]*fwd[1]+v[2]*fwd[2]
    if vz <= 0: return None
    return (w/2 + f_px*vx/vz, h/2 + h*centre_frac - f_px*vy/vz)

m = matrix(0, PITCH_RAW)
cx, cy_px = REF_W//2, REF_H//2 + CY_OFF
tilt = math.radians((2048-PITCH_RAW)*360.0/2048.0)
print("tilt %.2f deg, eye h %.2f cells, back %.2f" % (math.degrees(tilt),
      D/256*math.sin(tilt), D/256*math.cos(tilt)))
print("%-28s %-18s %-18s" % ("point (along,right,alt)", "ENGINE px", "OURS px"))
for along, right, alt in [(0,0,0),(10,0,0),(20,0,0),(39,0,0),(10,5,0),
                          (0,0,1.0),(20,0,0.4),(-16,0,0)]:
    e = project(m, int(right*256), int(alt*256), int(along*256), cx, cy_px)
    g = godot(along, right, alt, REF_W, REF_H, ZOOM/32.0, CY_OFF/REF_H, tilt)
    fmt = lambda p: "off-screen" if p is None else "(%7.1f,%7.1f)" % p
    print("%-28s %-18s %-18s" % ("(%s,%s,%s)"%(along,right,alt), fmt(e), fmt(g)))

# Where does the SEA HORIZON land? Walk out until the drop turns the ground back down.
best=None
for i in range(1, 2000):
    a = i*0.25
    p = project(m, 0, 0, int(a*256), cx, cy_px)
    if p and (best is None or p[1] < best[1]): best = p
print("\nhorizon (highest sea point): y=%.1f px = %.1f%% of frame" % (best[1], 100*best[1]/REF_H))
