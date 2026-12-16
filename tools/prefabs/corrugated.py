"""Corrugated iron: a prefab for our mods and anyone's (hers 12-04: "make it reuseable for any of our mods + everyone else", "can just become corrugated_iron.i3d", "you either
pull it or repeat it"). WAILA is the library. The prefab is a plain i3d, FS25_whatAmILookingAt/prefabs/corrugated_iron/corrugated_iron.i3d: one sheet 1 x 1 m, ridges along z
(z 0..1), x 0..1, its top at y 0, in two shades (nodes sheetLight, sheetDark). Not in WAILA's mod zip: a model in another mod cannot load it at run time anyway.
  Anyone: open it in the GIANTS Editor, copy the sheet into your model, repeat it (scale it along z to your roof's length).
  Our build tools: CI.roof(metal, metal2, x0, x1, z0, z1, y_z0, y_z1) pulls the sheet from the i3d and repeats it over the roof into your meshes; CI.MATERIALS % (id1, id2)
  gives the two materials for your i3d.
  Variants later (rusted, palm leaves ...): another prefabs/<name>/<name>.i3d on the same 1 x 1 m tile, roof(..., prefab="<name>").
  ~/.venvs/engrave/bin/python tools/prefabs/corrugated.py          (writes the i3d from corrugated() below)"""
import math, os, sys

HERE = os.path.dirname(os.path.abspath(__file__))
WAILA = os.path.dirname(os.path.dirname(HERE))
sys.path.insert(0, os.path.join(os.path.dirname(HERE), "lib"))
import mesh as H
import shapes_io as S

PERIOD, AMP = 0.2, 0.028          # the corrugation: 20 cm ridges, 2.8 cm high
THICK = 0.03                      # the sheet
LAP = 0.012                       # every other sheet this much higher: it lies on its neighbours' edges
MATERIALS = ('    <Material name="metal" materialId="%d" diffuseColor="0.50 0.53 0.57 1" specularColor="0.55 0.55 0.55"/>\n'
             '    <Material name="metal2" materialId="%d" diffuseColor="0.40 0.42 0.46 1" specularColor="0.6 0.6 0.6"/>')


def prefab_path(name): return os.path.join(WAILA, "prefabs", name, name + ".i3d")


def corrugated(m, x0, x1, z0, z1, thick=THICK, y_back=0.0, y_front=0.0, y_off=0.0):
    """one sheet made from scratch: ridges along z from z0 (y_back) to z1 (y_front), x0..x1 across; columns of 6 samples per ridge, a top and an underside with their own normals.
    The cut ends and edges are thin and left open (fascias hide them). First made for HorseDynamics' sheds (make_vet_station.py)."""
    n = max(1, int(round((x1 - x0) / PERIOD * 6))); slope = (y_front - y_back) / (z1 - z0)
    for side in (1, -1):
        cols = []
        for i in range(n + 1):
            x = x0 + (x1 - x0) * i / n
            ph = 2 * math.pi * (x - x0) / PERIOD
            dy = AMP * math.sin(ph); dydx = AMP * 2 * math.pi / PERIOD * math.cos(ph)
            nx, ny, nz = -dydx, 1.0, -slope
            l = math.sqrt(nx * nx + ny * ny + nz * nz); nx, ny, nz = nx / l, ny / l, nz / l
            yb = y_back + y_off + dy - (0 if side == 1 else thick); yf = y_front + y_off + dy - (0 if side == 1 else thick)
            u = (x - x0) / 1.2
            a = m.vert((x, yb, z0), (side * nx, side * ny, side * nz), (u, 0.0)); b = m.vert((x, yf, z1), (side * nx, side * ny, side * nz), (u, (z1 - z0) / 1.2))
            cols.append((a, b))
        for i in range(n):
            a0, b0 = cols[i]; a1, b1 = cols[i + 1]
            if side == 1: m.quad(a0, b0, b1, a1)
            else: m.quad(a0, a1, b1, b0)


def make():
    """writes prefabs/corrugated_iron/corrugated_iron.i3d + .i3d.shapes: the 1 x 1 m sheet, once per shade"""
    out = os.path.dirname(prefab_path("corrugated_iron"))
    os.makedirs(out, exist_ok=True)
    m = H.Mesh(); corrugated(m, 0.0, 1.0, 0.0, 1.0)
    ents = []
    for sid in (1, 2):
        P, N, U, T, subs = H.merge([(m, 1)])
        ents.append(H.Raw(1, H.visual_entity("sheet", sid, P, N, U, T, subs, ["metal"])))
    S.write(os.path.join(out, "corrugated_iron.i3d.shapes"), type("SF", (), {"header": type("Hd", (), {"version": 10, "seed": 113})(), "entities": ents})())
    xml = ('<?xml version="1.0" encoding="iso-8859-1"?>\n\n<i3D name="corrugated_iron" version="1.6" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance" xsi:noNamespaceSchemaLocation="http://i3d.giants.ch/schema/i3d-1.6.xsd">\n'
           '  <Asset>\n    <Export program="FS25_whatAmILookingAt tools/prefabs/corrugated.py" version="1"/>\n  </Asset>\n'
           '  <Materials>\n' + MATERIALS % (1, 2) + '\n  </Materials>\n'
           '  <Shapes externalShapesFile="corrugated_iron.i3d.shapes">\n  </Shapes>\n'
           '  <Scene>\n'
           '    <Shape name="sheetLight" shapeId="1" materialIds="1" castsShadows="true" receiveShadows="true" nodeId="1"/>\n'
           '    <Shape name="sheetDark" translation="1 0 0" shapeId="2" materialIds="2" castsShadows="true" receiveShadows="true" nodeId="2"/>\n'
           '  </Scene>\n</i3D>\n')
    open(prefab_path("corrugated_iron"), "w", encoding="iso-8859-1").write(xml)
    print("wrote", prefab_path("corrugated_iron"), len(m.p), "vertices")


_pulled = {}
def pull(prefab="corrugated_iron"):
    """the prefab's first shape, read back from its i3d.shapes: (positions, normals, uvs, triangles)"""
    if prefab not in _pulled:
        import i3d_shapes_models as Mo
        raw, sf = S.read(prefab_path(prefab) + ".shapes")
        s = Mo.parse_shape_entity(sf.entities[0], sf.header.version)
        uv = s.uv_sets[0]
        U = [(q.u, q.v) if hasattr(q, "u") else (q[0], q[1]) for q in uv]
        _pulled[prefab] = ([(p.x, p.y, p.z) for p in s.positions], [(n.x, n.y, n.z) for n in s.normals], U, [(t.p1 - 1, t.p2 - 1, t.p3 - 1) for t in s.triangles])
    return _pulled[prefab]


def repeat(m, x0, x1, z0, z1, y_z0, y_z1, prefab="corrugated_iron"):
    """one tile into m, stretched over x0..x1, z0..z1, its top from y_z0 at z0 to y_z1 at z1 (a shear: the ridges stay upright)"""
    P, N, U, T = pull(prefab)
    sx, sz, k = x1 - x0, z1 - z0, (y_z1 - y_z0) / (z1 - z0)
    base = len(m.p)
    for (x, y, z), (nx, ny, nz), uv in zip(P, N, U):
        n = (nx / sx, ny, -k * ny + nz / sz); l = math.sqrt(sum(c * c for c in n))
        m.vert((x0 + x * sx, y_z0 + y + k * z * sz, z0 + z * sz), tuple(c / l for c in n), (uv[0] * sx, uv[1] * sz))
    m.t += [(base + a, base + b, base + c) for a, b, c in T]


def roof(metal, metal2, x0, x1, z0, z1, y_z0, y_z1, sheet=1.0, prefab="corrugated_iron"):
    """a mono-pitch roof: tiles of about `sheet` m across x0..x1, alternately into metal and metal2, every other one LAP higher; ridges from z0 (height y_z0) to z1 (y_z1)"""
    n = max(1, int(round((x1 - x0) / sheet)))
    for i in range(n):
        lap = 0.0 if i % 2 == 0 else LAP
        repeat(metal if i % 2 == 0 else metal2, x0 + (x1 - x0) * i / n, x0 + (x1 - x0) * (i + 1) / n, z0, z1, y_z0 + lap, y_z1 + lap, prefab)


if __name__ == "__main__":
    make()
