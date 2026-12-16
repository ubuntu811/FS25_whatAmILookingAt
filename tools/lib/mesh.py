"""Meshes and .i3d.shapes entities for our build tools (the library part of FS25_HorseDynamics/tools/make_hitching_post.py, moved to WAILA 12-04: WAILA is the library).
Mesh: vert(p, n, uv) -> index, quad(a, b, c, d); box, cylinder, torus; merge; shape_entity / visual_entity; Raw (what shapes_io.write wants)."""
import math, os, struct, sys
here = os.path.dirname(os.path.abspath(__file__)); sys.path.insert(0, here)
import shapes_io as S

SIDES = 14

class Mesh:
    def __init__(self): self.p, self.n, self.uv, self.t = [], [], [], []
    def vert(self, p, n, uv): self.p.append(p); self.n.append(n); self.uv.append(uv); return len(self.p) - 1
    def quad(self, a, b, c, d): self.t += [(a, b, c), (a, c, d)]      # counter-clockwise seen from outside

def box(m, cx, cy, cz, hx, hy, hz, uvscale=1.0):
    faces = [((1, 0, 0), (0, 1, 0), (0, 0, 1)), ((-1, 0, 0), (0, 1, 0), (0, 0, -1)), ((0, 1, 0), (0, 0, 1), (1, 0, 0)),
             ((0, -1, 0), (0, 0, -1), (1, 0, 0)), ((0, 0, 1), (0, 1, 0), (-1, 0, 0)), ((0, 0, -1), (0, 1, 0), (1, 0, 0))]
    h = (hx, hy, hz)
    for n, up, right in faces:
        # the face's centre, then four corners: right*u + up*v
        c = [cx + n[0] * hx, cy + n[1] * hy, cz + n[2] * hz]
        ru = abs(right[0]) * hx + abs(right[1]) * hy + abs(right[2]) * hz
        vu = abs(up[0]) * hx + abs(up[1]) * hy + abs(up[2]) * hz
        idx = []
        for su, sv in ((-1, -1), (1, -1), (1, 1), (-1, 1)):
            p = tuple(c[i] + right[i] * ru * su + up[i] * vu * sv for i in range(3))
            idx.append(m.vert(p, n, ((su + 1) * ru * uvscale, (sv + 1) * vu * uvscale)))
        # winding: (n x) check by the cross product
        a, b, cc = [m.p[i] for i in idx[:3]]
        e1 = tuple(b[i] - a[i] for i in range(3)); e2 = tuple(cc[i] - a[i] for i in range(3))
        cr = (e1[1] * e2[2] - e1[2] * e2[1], e1[2] * e2[0] - e1[0] * e2[2], e1[0] * e2[1] - e1[1] * e2[0])
        if cr[0] * n[0] + cr[1] * n[1] + cr[2] * n[2] > 0: m.quad(*idx)
        else: m.quad(idx[0], idx[3], idx[2], idx[1])

def cylinder(m, cx, cz, y0, y1, r, sides=SIDES, uvscale=1.0):
    # side wall (smooth normals) + a flat top cap
    ring0, ring1 = [], []
    for i in range(sides + 1):
        a = 2 * math.pi * i / sides; nx, nz = math.cos(a), math.sin(a)
        u = i / sides * 2 * math.pi * r * uvscale
        ring0.append(m.vert((cx + r * nx, y0, cz + r * nz), (nx, 0, nz), (u, 0)))
        ring1.append(m.vert((cx + r * nx, y1, cz + r * nz), (nx, 0, nz), (u, (y1 - y0) * uvscale)))
    for i in range(sides):
        m.quad(ring0[i + 1], ring0[i], ring1[i], ring1[i + 1])
    top = m.vert((cx, y1, cz), (0, 1, 0), (0, 0))
    cap = [m.vert((cx + r * math.cos(2 * math.pi * i / sides), y1, cz + r * math.sin(2 * math.pi * i / sides)), (0, 1, 0), (r * uvscale, r * uvscale)) for i in range(sides + 1)]
    for i in range(sides):
        m.t.append((top, cap[i + 1], cap[i]))

def torus(m, cx, cy, cz, R, r, major=20, minor=8):
    # a ring in the x-y plane (it faces +z) round (cx, cy, cz)
    rows = []
    for i in range(major + 1):
        a = 2 * math.pi * i / major; ca, sa = math.cos(a), math.sin(a)
        row = []
        for j in range(minor + 1):
            b = 2 * math.pi * j / minor; cb, sb = math.cos(b), math.sin(b)
            nx, ny, nz = ca * cb, sa * cb, sb
            row.append(m.vert((cx + (R + r * cb) * ca, cy + (R + r * cb) * sa, cz + r * sb), (nx, ny, nz), (i / major, j / minor)))
        rows.append(row)
    for i in range(major):
        for j in range(minor):
            m.quad(rows[i][j], rows[i + 1][j], rows[i + 1][j + 1], rows[i][j + 1])
    return

def merge(parts):
    """parts: list of (Mesh, material slot): returns (positions, normals, uvs, indices, subsets [(fv, nv, fi, ni)])"""
    P, N, U, T, subsets = [], [], [], [], []
    for m, _ in parts:
        fv, fi = len(P), len(T)
        P += m.p; N += m.n; U += m.uv
        for a, b, c in m.t: T += [a + fv, b + fv, c + fv]
        subsets.append((fv, len(m.p), fi, len(m.t) * 3))
    return P, N, U, T, subsets

# ---------- the entity (v10 SHAPE): part header, bounding sphere, counts, options, subsets, slot names, indices, positions, normals, uv1, no attachments
def align(buf, n):
    while len(buf) % n: buf.append(0)

def tangents_of(P, N, U, T):
    """per-vertex tangents (x, y, z, handedness) of a mesh by its uvs, as the game's building meshes have them (2026-11-23: the building shader needs them and a second uv set)"""
    n = len(P)
    tan = [[0.0, 0.0, 0.0] for _ in range(n)]; bit = [[0.0, 0.0, 0.0] for _ in range(n)]
    for k in range(0, len(T), 3):
        i0, i1, i2 = T[k], T[k + 1], T[k + 2]
        e1 = [P[i1][j] - P[i0][j] for j in range(3)]; e2 = [P[i2][j] - P[i0][j] for j in range(3)]
        du1, dv1 = U[i1][0] - U[i0][0], U[i1][1] - U[i0][1]; du2, dv2 = U[i2][0] - U[i0][0], U[i2][1] - U[i0][1]
        det = du1 * dv2 - du2 * dv1
        if abs(det) < 1e-12: continue
        r = 1.0 / det
        tv = [(e1[j] * dv2 - e2[j] * dv1) * r for j in range(3)]; bv = [(e2[j] * du1 - e1[j] * du2) * r for j in range(3)]
        for i in (i0, i1, i2):
            for j in range(3): tan[i][j] += tv[j]; bit[i][j] += bv[j]
    out = []
    for i in range(n):
        nx, ny, nz = N[i]; tx, ty, tz = tan[i]
        d = nx * tx + ny * ty + nz * tz
        tx, ty, tz = tx - nx * d, ty - ny * d, tz - nz * d
        L = math.sqrt(tx * tx + ty * ty + tz * tz)
        if L < 1e-9:                                   # (a degenerate uv: any vector across the normal)
            tx, ty, tz = (1.0, 0.0, 0.0) if abs(nx) < 0.9 else (0.0, 1.0, 0.0)
            d = nx * tx + ny * ty + nz * tz; tx, ty, tz = tx - nx * d, ty - ny * d, tz - nz * d; L = math.sqrt(tx * tx + ty * ty + tz * tz) or 1.0
        tx, ty, tz = tx / L, ty / L, tz / L
        cx, cy, cz = ny * tz - nz * ty, nz * tx - nx * tz, nx * ty - ny * tx
        w = 1.0 if (cx * bit[i][0] + cy * bit[i][1] + cz * bit[i][2]) >= 0 else -1.0
        out.append((tx, ty, tz, w))
    return out

def shape_entity(name, sid, P, N, U, T, subsets, slots, attachments=(), tangents=None, skin=None, uv2=None, cpu=False, colors=None):
    assert len(P) <= 65535
    b = bytearray()
    nm = name.encode("ascii"); b += struct.pack("<i", len(nm)); b += nm; align(b, 4); b += struct.pack("<I", sid)
    lo = [min(p[i] for p in P) for i in range(3)]; hi = [max(p[i] for p in P) for i in range(3)]
    c = [(lo[i] + hi[i]) / 2 for i in range(3)]; rad = max(math.dist(c, p) for p in P)
    b += struct.pack("<4f", c[0], c[1], c[2], rad)
    options = (0x01000000 if cpu else 0) | 0x3 | (0x80 if tangents is not None else 0) | (0x40 if skin is not None else 0) | (0x4 if uv2 is not None else 0) | (0x20 if colors is not None else 0)          # (cpu: the engine may read the mesh back, as a fill volume's: the game's own carry this bit)      # normals + uv1 (+ tangents: the normal map needs them) (+ skinning: 4 weights and 4 bone indices per vertex)
    b += struct.pack("<IIII", len(T), len(subsets), len(P), options)
    b += struct.pack("<f", 0.0)                       # vtxCompression
    for fv, nv, fi, ni, *rest in subsets:
        # uv density: area of uv per area of surface, 1.0 is fine for flat-coloured materials (a copy of a game shape keeps its own)
        b += struct.pack("<IIII", fv, nv, fi, ni) + struct.pack("<f", rest[0] if rest else 1.0)
        if uv2 is not None: b += struct.pack("<f", 1.0)                       # (one uv density per uv set)
    for s in slots:
        sn = s.encode("ascii"); b += struct.pack("<H", len(sn)) + sn; align(b, 2)
    align(b, 4)
    b += struct.pack("<%dH" % len(T), *T); align(b, 4)
    for p in P: b += struct.pack("<3f", *p)
    for n in N: b += struct.pack("<3f", *n)
    if tangents is not None:
        for t in tangents: b += struct.pack("<4f", *t)
    for u in U: b += struct.pack("<2f", *u)
    if uv2 is not None:                                # (a second uv set: the building shader wants one)
        for u in uv2: b += struct.pack("<2f", *u)
    if colors is not None:                             # (vertex colours, after the uv sets)
        for c_ in colors: b += struct.pack("<4f", *c_)
    if skin is not None:                              # skinned: per vertex 4 float weights, then 4 byte indices into the scene node's skinBindNodeIds
        weights, indices = skin
        for w in weights: b += struct.pack("<4f", *w)
        for i in indices: b += struct.pack("<4B", *i)
    b += struct.pack("<I", len(attachments))          # attachments: (flags, bytes) each (flags 2 = a cooked convex hull, see make_horse_ball.convex_hull_block)
    for flags, data in attachments:
        b += struct.pack("<I", flags) + struct.pack("<i", len(data)) + data
    return bytes(b)

def visual_entity(name, sid, P, N, U, T, subsets, slots, **kw):
    """a shape the game's building shader can draw: tangents and a second uv set as its own building meshes have (the shader's red tint of a hovered placeable lives there)"""
    return shape_entity(name, sid, P, N, U, T, subsets, slots, tangents=tangents_of(P, N, U, T), uv2=U, **kw)

class Raw:                                            # what shapes_io.write wants of an entity
    def __init__(self, t, data): self.type, self.data = t, data
