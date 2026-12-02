# -*- coding: utf-8 -*-
"""Kobo Libra Colour（カバー装着状態）のダミーモデル生成。
実測ベース: 高さ162 / 平らな部分の厚さ13.5 / ボタン側カーブ最厚部15.5（mm）
幅150は裸幅144.6からの推定（未実測）。角の丸みは付けない（当たる側＝保守的な形状）。
"""
import numpy as np, math, re, os

OUT = os.path.dirname(os.path.abspath(__file__))

def nrm2(poly, i):
    n = len(poly); p = poly[i]; q = poly[(i + 1) % n]; r = poly[(i - 1) % n]
    a = q - p; b = r - p
    return np.array([-a[1], a[0]]), np.array([b[1], -b[0]])

def in_tri(p, a, b, c):
    def s(p1, p2, p3): return (p1[0]-p3[0])*(p2[1]-p3[1])-(p2[0]-p3[0])*(p1[1]-p3[1])
    d1, d2, d3 = s(p,a,b), s(p,b,c), s(p,c,a)
    return not (((d1<0) or (d2<0) or (d3<0)) and ((d1>0) or (d2>0) or (d3>0)))

def ear_clip(poly):
    idx = list(range(len(poly))); tris = []
    def area2(idxs):
        s = 0.0
        for i in range(len(idxs)):
            p = poly[idxs[i]]; q = poly[idxs[(i+1) % len(idxs)]]
            s += p[0]*q[1]-q[0]*p[1]
        return s
    if area2(idx) < 0: idx = idx[::-1]
    guard = 0
    while len(idx) > 3 and guard < 10000:
        guard += 1; m = len(idx); done = False
        for k in range(m):
            ip, ic, inx = idx[(k-1) % m], idx[k], idx[(k+1) % m]
            a, b, c = poly[ip], poly[ic], poly[inx]
            cr = (b[0]-a[0])*(c[1]-b[1])-(b[1]-a[1])*(c[0]-b[0])
            if cr <= 0: continue
            if any(in_tri(poly[j], a, b, c) for j in idx if j not in (ip, ic, inx)): continue
            tris.append((ip, ic, inx)); idx.pop(k); done = True; break
        if not done: break
    if len(idx) == 3: tris.append(tuple(idx))
    return tris

class Solid:
    def __init__(self): self.faces = []
    def add(self, p0, p1, p2):
        p0, p1, p2 = np.asarray(p0, float), np.asarray(p1, float), np.asarray(p2, float)
        n = np.cross(p1-p0, p2-p0); L = np.linalg.norm(n)
        n = n/L if L > 0 else np.array([0.0, 0.0, 1.0])
        self.faces.append((p0, p1, p2, n))
    def merge(self, other): self.faces.extend(other.faces)

def extrude(prof, z0, z1):
    s = Solid(); n = len(prof)
    for i in range(n):
        p, q = prof[i], prof[(i+1) % n]
        nr_out, nr_in = nrm2(prof, i)
        nr = nr_out if np.dot(nr_out, q-p) >= 0 else nr_in
        n3 = np.array([nr[0], nr[1], 0.0]); _L = np.linalg.norm(n3); n3 = n3 / _L if _L > 0 else np.array([0.0, 0.0, 1.0])
        A = np.array([p[0], p[1], z0]); B = np.array([q[0], q[1], z0])
        C = np.array([q[0], q[1], z1]); D = np.array([p[0], p[1], z1])
        s.faces.append((A, B, C, n3)); s.faces.append((A, C, D, n3))
    for (i, j, k) in ear_clip(prof):
        pts = [np.array([prof[m][0], prof[m][1], z0]) for m in (i, j, k)]
        s.faces.append((pts[0], pts[2], pts[1], np.array([0.0, 0.0, -1.0])))
        pts = [np.array([prof[m][0], prof[m][1], z1]) for m in (i, j, k)]
        s.faces.append((pts[0], pts[1], pts[2], np.array([0.0, 0.0, 1.0])))
    return s

def write_stl(solid, path, name):
    with open(path, "w") as f:
        f.write(f"solid {name}\n")
        for (p0, p1, p2, n) in solid.faces:
            f.write(f" facet normal {n[0]:.6e} {n[1]:.6e} {n[2]:.6e}\n  outer loop\n")
            for p in (p0, p1, p2):
                f.write(f"   vertex {p[0]:.6e} {p[1]:.6e} {p[2]:.6e}\n")
            f.write("  endloop\n endfacet\n")
        f.write(f"endsolid {name}\n")
    print(f"STL: {path} ({len(solid.faces)} facets)")

# 側面プロファイル（x=幅方向: 0=薄い側の端 / 150=ボタン側, y=厚さ）
prof = [np.array(p, float) for p in [
    (0, 0), (150, 0), (150, 15.5), (138, 15.4), (122, 14.8),
    (100, 14.1), (70, 13.6), (30, 13.5), (0, 13.5)]]
raw = extrude(prof, 0, 162)   # raw座標: (幅, 厚さ, 高さ)

# 単体モデル: (X=幅, Y=高さ, Z=厚さ) ＝ 裏面を下に寝かせた姿勢
dummy = Solid()
for (a, b, c, n) in raw.faces:
    def S(p): return np.array([p[0], p[2], p[1]])
    dummy.faces.append((S(a), S(c), S(b), np.array([n[0], n[2], n[1]])))
write_stl(dummy, f"{OUT}/kobo-libra-colour-dummy.stl", "kobo_libra_colour_dummy")

# スタンドに載せた確認用: 組立STL（65°）＋ 端末（ポケットに着座）
asm = Solid()
txt = open(f"{OUT}/kobo-stand-adjustable.stl").read()
for m in re.finditer(r"facet normal ([-\d.e+]+) ([-\d.e+]+) ([-\d.e+]+)\s+outer loop\s+vertex ([-\d.e+]+) ([-\d.e+]+) ([-\d.e+]+)\s+vertex ([-\d.e+]+) ([-\d.e+]+) ([-\d.e+]+)\s+vertex ([-\d.e+]+) ([-\d.e+]+) ([-\d.e+]+)", txt):
    v = [float(x) for x in m.groups()]
    asm.faces.append((np.array(v[3:6]), np.array(v[6:9]), np.array(v[9:12]), np.array(v[0:3])))

th = math.radians(65.0)
u = np.array([-math.cos(th), math.sin(th)])   # 背面方向（側面図）
nv = np.array([math.sin(th), math.cos(th)])   # 厚さ方向（背面→前面）
C0 = np.array([14.0, 2.0])
placed = Solid()
for (a, b, c, n) in dummy.faces:
    def T(p):  # p=(幅w, 高さh, 厚さt) → スタンド座標 (x, y, z)
        w, h, t = p
        xz = C0 + h * u + t * nv
        return np.array([xz[0], 8.0 + w, xz[1]])
    nw, nh, nt = n
    nxz = nh * u + nt * nv
    placed.faces.append((T(a), T(b), T(c), np.array([nxz[0], nw, nxz[1]])))
asm.merge(placed)
write_stl(asm, f"{OUT}/kobo-stand-check.stl", "kobo_stand_check")
