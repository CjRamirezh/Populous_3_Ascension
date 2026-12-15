"""Coherent noise for the sculpted stone head (numpy only, so it runs both in
system Python - tools/blender/sculpt_head.py - and inside Blender's Python -
tools/blender/paint_head.py). Deterministic: integer-lattice hashes, no RNG."""
import numpy as np


def _hash3(ix, iy, iz, seed):
    h = (ix * 73856093) ^ (iy * 19349663) ^ (iz * 83492791) ^ (seed * 2654435761)
    h = (h ^ (h >> 13)) * 1274126177
    h = h ^ (h >> 16)
    return (h & 0xFFFFFF).astype(np.float64) / float(0xFFFFFF)


def value_noise(P, freq, seed):
    """Coherent 3D value noise in -1..1 (quintic fade)."""
    Q = P * freq
    i = np.floor(Q).astype(np.int64)
    f = Q - i
    u = f * f * f * (f * (f * 6 - 15) + 10)
    out = 0.0
    for dx in (0, 1):
        for dy in (0, 1):
            for dz in (0, 1):
                w = ((u[:, 0] if dx else 1 - u[:, 0]) * (u[:, 1] if dy else 1 - u[:, 1])
                     * (u[:, 2] if dz else 1 - u[:, 2]))
                out = out + w * _hash3(i[:, 0] + dx, i[:, 1] + dy, i[:, 2] + dz, seed)
    return out * 2.0 - 1.0


def fbm(P, freq, seed, octaves=4):
    s = 0.0
    a = 1.0
    norm = 0.0
    for o in range(octaves):
        s = s + a * value_noise(P, freq * (2.03 ** o), seed + 17 * o)
        norm += a
        a *= 0.5
    return s / norm


def cellular_f1(P, cell, seed):
    """Distance to the nearest jittered feature point, in units of `cell`."""
    Q = P / cell
    i = np.floor(Q).astype(np.int64)
    best = np.full(len(P), 9.0)
    for dx in (-1, 0, 1):
        for dy in (-1, 0, 1):
            for dz in (-1, 0, 1):
                cx, cy, cz = i[:, 0] + dx, i[:, 1] + dy, i[:, 2] + dz
                fp = np.stack([cx + _hash3(cx, cy, cz, seed),
                               cy + _hash3(cx, cy, cz, seed + 1),
                               cz + _hash3(cx, cy, cz, seed + 2)], axis=1)
                best = np.minimum(best, np.linalg.norm(Q - fp, axis=1))
    return best
