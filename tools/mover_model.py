#!/usr/bin/env python3
"""Python re-code of FUN_004e6d00's walking half (and FUN_004044b0), checked
against gamedata/oracle/mv_walk.json / mv_door.json (docs/engine/decodes/
mover.md §1.3). The reference a GDScript port is written from.

    python3 tools/mover_model.py [gamedata/oracle] [-v] [--perturb N]

`--perturb N` flips one detail of the model (1 no slope gain, 2 the 0x10000
fold — does NOT bite, see mover.md (**), 3 mask the divisor facing, 4 no
arrival clamp, 5 no 32-turn re-route clause, 6 sidestep under a clamped turn,
7 fan starts on the other side, 8 the door's facing index rounded); every
other perturbation must make cases fail."""
import json, math, os, struct, sys
import pefile

EXE = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'oldgamefiles', 'extracted', 'D3DPopTB.exe')
pe = pefile.PE(EXE, fast_load=True)
BASE = pe.OPTIONAL_HEADER.ImageBase
SIN = struct.unpack('<2048i', pe.get_data(0x5ddde8 - BASE, 4 * 2048))
COS = struct.unpack('<2048i', pe.get_data(0x5de5e8 - BASE, 4 * 2048))
ATAN = [int(math.atan(k / 256.0) * 1024.0 / math.pi) for k in range(257)]
P = int(sys.argv[sys.argv.index('--perturb') + 1]) if '--perturb' in sys.argv else 0

MAX_TURN = 256
H_CLAMP, V_CLAMP = 192, 512


def s16(v):
    v &= 0xffff
    return v - 0x10000 if v >= 0x8000 else v


def tdiv(a, b):
    q = abs(a) // abs(b)
    return q if (a >= 0) == (b >= 0) else -q


def atan_e(x, y):
    ax, ay = abs(x), abs(y)
    if ax == 0 and ay == 0:
        return 0
    t = ATAN
    if x >= 0 and y >= 0:
        return 0x200 + t[(ay << 8) // ax] if ax >= ay else 0x400 - t[(ax << 8) // ay]
    if x >= 0:
        return 0x200 - t[(ay << 8) // ax] if ax >= ay else t[(ax << 8) // ay]
    if y >= 0:
        return 0x600 - t[(ay << 8) // ax] if ax >= ay else 0x400 + t[(ax << 8) // ay]
    return (0x600 + t[(ay << 8) // ax]) & 0x7ff if ax >= ay else (0x800 - t[(ax << 8) // ay]) & 0x7ff


def isqrt(n):
    return math.isqrt(n) if n > 0 else 0


def impulse(speed, a):
    """FUN_004e93f0 on flat ground: fall 0 -> m = 1 -> +speed*16 >> 8."""
    a &= 0x7ff
    k = (((1 << 8) >> 4) * speed) >> 8
    if P == 1:
        k = 0
    speed += k
    if speed < 3:
        speed = 3
    return s16((SIN[a] * speed) >> 16), s16((COS[a] * speed) >> 16)


class World:
    def __init__(self, c):
        self.ne = set(c['no_entry_cells'])
        self.bl = set(c['building_cells'])
        self.wa = set(c['water_cells'])
        self.ho = set(c['blocked_halfcells'])

    def step(self, f0c, x, y):                                # FUN_005178d0
        cell = ((x >> 9) & 127) + 128 * ((y >> 9) & 127)
        if cell in self.bl:
            return 0 if (f0c & 0x20000000) else 1
        if cell in self.ne:
            return 2
        h = ((x >> 8) & 0xff) + 256 * ((y >> 8) & 0xff)
        if h in self.ho:
            return 3
        if cell in self.wa:
            return 4
        return 0


def fold7a10(a, b):                    # FUN_004e7a10's per-axis distance
    d = abs(s16(a) - s16(b))
    if d > 0x7fff:
        d = (0xffff if P != 2 else 0x10000) - d
    return d


def dist2(a, b):                       # FUN_00450450
    out = 0
    for i in range(2):
        d = s16(b[i]) - s16(a[i])
        if abs(d) > 0x8000:
            d = 0x10000 - abs(d)
        out += d * d
    return out


def walk(c):
    W = World(c)
    x, y = c['x'], c['y']
    f = c['c0c_in']
    face = c['face_in']
    phase = c['phase']
    hold, b65, b66 = c['hold_in'], c['b65_in'], c['b66_in']
    spd_field = s16(c['speed'])
    tx, ty = c['tx'], c['ty']
    drawn = None
    vel = None
    clamped = False
    if phase & 3 == 0:
        f |= 0x1000
    if (f & 0x1000) and not (f & 0x800):
        if f & 0x80:
            want = s16(tx)
        elif (tx | (ty << 16)) == (x | (y << 16)):
            want = s16(face)
        else:
            want = atan_e(s16(tx - x), -s16(ty - y)) & 0x7ff
        if c['b7e']:
            fc = s16(face)
            d = want - fc
            mag = abs(d)
            if mag > 0x400:
                mag = 0x800 - mag
            sign = 0
            if d:
                if abs(d) > 0x400:
                    d = d + 0x800 if d < 0 else d - 0x800
                sign = -1 if d < 0 else 1
            new = tdiv(mag, c['b7e']) * sign + fc
            if P == 3:
                new &= 0x7ff
            face = new & 0xffff
        elif f & 0x200000:
            face = want & 0xffff
        else:
            fc = s16(face)
            d = want - fc
            mag = abs(d)
            if mag > 0x400:
                mag = 0x800 - mag
            sign = 0
            if d:
                if abs(d) > 0x400:
                    d = d + 0x800 if d < 0 else d - 0x800
                sign = -1 if d < 0 else 1
            if mag > MAX_TURN:
                clamped = True
                mag = MAX_TURN
            face = (mag * sign + fc) & 0x7ff
        if not clamped:
            f &= ~0x1000
    if not (f & 0x20):
        drawn = face
        if f & 0x8000:
            drawn = (face + 0x400) & 0x7ff
    speed = spd_field
    if (f & 0x200) and not (f & 0x80) and P != 4:
        if fold7a10(x, tx) < 0x438 and fold7a10(y, ty) < 0x438:
            d2 = dist2((tx, ty), (x, y))
            if speed * speed > d2:
                speed = isqrt(d2)
    nx, ny = x, y
    vz_out = None
    if speed != 0:
        # FUN_004e9950
        if not (f & 0x800):
            if b65 <= 99:
                b65 += 1
        else:
            hold = s16(hold - 1)
            if hold > 0:
                if not (f & 0x80) and (phase & 0x1f) == 0 and P != 5:
                    f |= 0x80000000
            else:
                b65 = 0
                hold = 0
                f = (f & ~0x800 & ~0x20000000) | 0x1000
        vx, vy = impulse(speed, face)
        vx = max(-H_CLAMP, min(H_CLAMP, vx))
        vy = max(-H_CLAMP, min(H_CLAMP, vy))
        vel = (vx, vy)
        cx, cy = (x + vx) & 0xffff, (y + vy) & 0xffff
        if W.step(f, cx, cy) == 0:
            nx, ny = cx, cy
        elif clamped and P != 6:
            pass
        else:
            # FUN_004e9720
            f |= 0x800
            if b65 < 0x41:
                if b66 < 0x30:
                    b66 += 1
            else:
                b66 = 0
                f |= 0x80000000
            cell = ((x >> 9) & 127) + 128 * ((y >> 9) & 127)
            found = False
            if cell in W.bl:
                f |= 0x20000000
                hold = 0
                found = True
            else:
                sp = spd_field
                for _pass in range(2):
                    if found:
                        break
                    off = 0xaa
                    fc = s16(face)
                    dd = 1 if (b66 & 1) else -1
                    if P == 7:
                        dd = -dd
                    tog = False
                    for k in range(11):
                        if found:
                            break
                        ang = (off * dd + fc) & 0x7ff
                        ix, iy = impulse(sp, ang)
                        px, py = (x + ix) & 0xffff, (y + iy) & 0xffff
                        if W.step(f, px, py) == 0:
                            found = True
                            if hold < 1:
                                hold = s16((b66 + 1) * ((k >> 1) + 1)) >> 1
                            face = ang
                            nx, ny = px, py
                        was = tog
                        tog = not tog
                        if was:
                            off += 0xaa
                        dd = -dd
                    sp += spd_field
            if not found:
                h = ((x >> 8) & 0xff) + 256 * ((y >> 8) & 0xff)
                if h in W.ho:
                    f |= 0x80000
    return dict(c0c_out=f & 0xffffffff, face_out=face & 0xffff, drawn=drawn,
                hold_out=s16(hold), b65_out=b65, b66_out=b66, vel=vel,
                nx=nx, ny=ny)


def check_walk(path):
    d = json.load(open(path))
    F = d['fields']
    bad = {}
    n = 0
    for row in d['cases']:
        c = dict(zip(F, row))
        m = walk(c)
        n += 1
        errs = []
        for k in ('c0c_out', 'face_out', 'hold_out', 'b65_out', 'b66_out', 'nx', 'ny'):
            if m[k] != c[k]:
                errs.append(k)
        if m['drawn'] is not None and m['drawn'] != c['drawn_out']:
            errs.append('drawn')
        if m['vel'] is not None and (m['vel'][0] != c['vx'] or m['vel'][1] != c['vy']):
            errs.append('vel')
        if c['nz'] != 0:
            errs.append('nz')
        for e in errs:
            bad.setdefault(e, []).append(c)
    print('mv_walk: %d cases, %d field mismatches %s' % (
        n, sum(len(v) for v in bad.values()), {k: len(v) for k, v in bad.items()}))
    return bad


def check_door(path):
    d = json.load(open(path))
    bad = 0
    for model, face, bx, by, sh, recs, ox, oy in d['cases']:
        rec = dict((k, v) for k, v in recs)
        idx = tdiv(s16(face), 512) if P != 8 else ((s16(face) + 0x1ff) >> 9) & 3
        r = rec[sh[idx]]
        s8 = lambda v: v - 256 if v >= 128 else v
        ex = (bx - ((r[2] << 8) & 0xffff) + (s8(r[6]) << 6)) & 0xffff
        ey = (by - ((r[3] << 8) & 0xffff) + (s8(r[7]) << 6)) & 0xffff
        bad += (ex, ey) != (ox, oy)
    print('mv_door: %d cases, %d mismatches' % (len(d['cases']), bad))
    return bad


# FUN_004eadc0, the ON-FOOT half on a LAND route (docs/engine/decodes/
# waypoint_step.md). Perturbations: 20 radius test `< 0xe0`; 21 release at the
# last waypoint whatever +0x4f's cell; 22 fold with 0x10000 - d; 23 no 0xfe mask
# on the target (the raw half-cell, not the cell centre).
def waypoint_step(c):
    f = c['c0c_in']
    h, i, n = 'kept', c['i_in'], c['n']
    out = {'c0c': f, 'h': h, 'i': i, 'w53': (0x2222, 0x1111), 'w57': (0x4444, 0x3333),
           'g4f': (c['gx'], c['gy']), 'ref': c['ref_in'], 'live': c['live_in']}
    if f & 0x80000:                              # +0x0e & 8: sliding
        return out
    wp = c['wps'][i] if n >= 1 and i < n else (c['final'] if n < 1 else None)
    if wp is None:                               # i == n: reads past the list
        return None
    last = i >= n - 1
    m = 0xff if P == 23 else 0xfe
    tx = (((wp[0] & m) + 1) << 8) & 0xffff
    ty = (((wp[1] & m) + 1) << 8) & 0xffff

    def fold(a, b):
        d = abs(s16(a) - s16(b))
        if d > 0x7fff:
            d = (0x10000 if P == 22 else 0xffff) - d
        return d
    r = 0xe0 if P == 20 else 0xe1
    if not (fold(c['x'], tx) < r and fold(c['y'], ty) < r):
        return out                               # FUN_004ebab0 is true on land
    if not last:
        i += 1
        w = c['wps'][i]
        pt = ((((w[0] & 0xfe) + 1) << 8) & 0xffff, (((w[1] & 0xfe) + 1) << 8) & 0xffff)
        out.update(i=i, w53=pt, w57=pt, c0c=(f | 0x1000) & ~0x80)
        return out
    same = ((c['gx'] >> 8) & 0xfe) == ((tx >> 8) & 0xfe) \
        and ((c['gy'] >> 8) & 0xfe) == ((ty >> 8) & 0xfe)
    if same or P == 21:
        out['h'] = 0
        out['i'] = 0
        ref = out['ref']
        if ref > 0:
            ref -= 1
            if ref <= 0:
                out['live'] -= 1
        out['ref'] = ref
        g = (c['gx'], c['gy'])
        out.update(w53=g, w57=g, c0c=(f | 0x1000) & ~0x80)
        return out
    out['c0c'] = (f | 0x80000000) & 0xffffffff
    return out


def check_waypoint(path):
    d = json.load(open(path))
    names = d['fields']
    bad = skipped = 0
    for row in d['cases']:
        c = dict(zip(names, row))
        m = waypoint_step(c)
        if m is None:
            skipped += 1
            continue
        got = {'c0c': c['c0c_out'], 'h': 'kept' if c['h_out'] else 0, 'i': c['i_out'],
               'w53': (c['w53x'], c['w53y']), 'w57': (c['w57x'], c['w57y']),
               'g4f': (c['g4fx'], c['g4fy']), 'ref': c['ref_out'], 'live': c['live_out']}
        if any(m[k] != got[k] for k in got):
            bad += 1
            if bad <= 3 and '-v' in sys.argv:
                print(c, m, got)
    print('mv_waypoint: %d cases, %d mismatches, %d past-the-end skipped' % (
        len(d['cases']), bad, skipped))
    return bad


if __name__ == '__main__':
    args = [a for a in sys.argv[1:] if not a.startswith('-') and not a.isdigit()]
    out = args[0] if args else 'gamedata/oracle'
    b = check_walk(out + '/mv_walk.json')
    if '-v' in sys.argv:
        for k, v in b.items():
            c = v[0]
            print(k, c, walk(c))
    check_door(out + '/mv_door.json')
    check_waypoint(out + '/mv_waypoint.json')
