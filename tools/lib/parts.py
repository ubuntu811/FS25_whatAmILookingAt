"""Shared mesh parts for our build tools (WAILA is the library, 12-05): tubes (rod), lying cylinders (hcyl), flat polygons (face) and the collision hull block of a box.
Copied from FS25_Ecosphere/tools/make_eco_center.py and FS25_HorseDynamics/tools/make_horse_jumps.py (those still use their own copies)."""
import math, os, struct, sys
here = os.path.dirname(os.path.abspath(__file__)); sys.path.insert(0, here)
import mesh as H


def _sub(a, b): return [a[i] - b[i] for i in range(3)]
def _cross(a, b): return [a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0]]
def _unit(a):
    l = math.sqrt(sum(v * v for v in a)) or 1.0
    return [v / l for v in a]


def face(m, pts, out, uv=0.5):
    """a flat polygon facing `out` (wound to match)"""
    n = _unit(out)
    vs = [m.vert(tuple(p), tuple(n), ((p[0] + p[2]) * uv, p[1] * uv)) for p in pts]
    if sum(a * b for a, b in zip(_cross(_sub(pts[1], pts[0]), _sub(pts[2], pts[0])), n)) < 0: vs = vs[:1] + vs[:0:-1]
    for i in range(1, len(vs) - 1): m.t.append((vs[0], vs[i], vs[i + 1]))


def rod(m, a, b, r, sides=8, uv=1.0, caps=True):
    """a tube from a to b, closed at both ends"""
    d = _unit(_sub(b, a))
    u = _unit(_cross(d, [0, 1, 0] if abs(d[1]) < 0.9 else [1, 0, 0])); v = _cross(d, u)
    L = math.dist(a, b)
    rings = []
    for e in (a, b):
        ring = []
        for i in range(sides + 1):
            t = 2 * math.pi * i / sides
            nn = [u[k] * math.cos(t) + v[k] * math.sin(t) for k in range(3)]
            ring.append(m.vert(tuple(e[k] + r * nn[k] for k in range(3)), tuple(nn), (i / sides * 2 * math.pi * r * uv, (0 if e is a else L) * uv)))
        rings.append(ring)
    for i in range(sides):
        p0, p1, p2 = m.p[rings[0][i]], m.p[rings[1][i]], m.p[rings[0][i + 1]]
        out = m.n[rings[0][i]]
        tri = (rings[0][i], rings[1][i], rings[1][i + 1]), (rings[0][i], rings[1][i + 1], rings[0][i + 1])
        if sum(x * y for x, y in zip(_cross(_sub(p1, p0), _sub(p2, p0)), out)) > 0: m.t += [tri[0], tri[1]]
        else: m.t += [(t[0], t[2], t[1]) for t in tri]
    if caps:
        for e, s in ((a, -1), (b, 1)):
            face(m, [[e[k] + r * (u[k] * math.cos(2 * math.pi * i / sides) + v[k] * math.sin(2 * math.pi * i / sides)) for k in range(3)] for i in range(sides)], [s * x for x in d])


def hcyl(m, axis, c, length, r, sides=12):
    """a cylinder lying along x (axis 0) or z (axis 2), centred at c, closed"""
    a = list(c); b = list(c)
    a[axis] -= length / 2; b[axis] += length / 2
    rod(m, a, b, r, sides)


def vcyl(m, c, y0, y1, r, sides=12):
    """an upright cylinder at c = (x, z), closed"""
    rod(m, (c[0], y0, c[1]), (c[0], y1, c[1]), r, sides)


def hull_block(c, h):
    """The collision block of a box (centre c, half extents h): 'cm' + version 4, 8 vertices, 14 floats (margin, volume, centre of mass, inertia per unit mass about it) and the vertices."""
    margin = min(0.04, 0.35 * min(h))
    vol = 8 * h[0] * h[1] * h[2]
    ixx, iyy, izz = (h[1] ** 2 + h[2] ** 2) / 3, (h[0] ** 2 + h[2] ** 2) / 3, (h[0] ** 2 + h[1] ** 2) / 3
    b = b"cm\x04\x00" + struct.pack("<I", 8)
    b += struct.pack("<14f", margin, vol, c[0], c[1], c[2], ixx, 0, 0, 0, iyy, 0, 0, 0, izz)
    for sx in (-1, 1):
        for sy in (-1, 1):
            for sz in (-1, 1):
                b += struct.pack("<3f", c[0] + sx * (h[0] - margin), c[1] + sy * (h[1] - margin), c[2] + sz * (h[2] - margin))
    return b
