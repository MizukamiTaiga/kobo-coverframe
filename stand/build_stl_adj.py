#!/usr/bin/env python3
"""Kobo スタンド v2（角度調整式）: 形状検証 + 部品STL生成 + プレビュー描画。
構成: 側面フレーム×2（同一部品）/ 背板 / クロス板。角度は 55〜80° を 5°刻み、
側面フレームの刻み（ノッチ）にロックピンを落として固定するデッキチェア式。
座標: x=前方向, z=上, y=幅方向。背板のピボット軸 H=(4,10)。
"""
import math, os
import numpy as np
import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
from mpl_toolkits.mplot3d.art3d import Poly3DCollection

OUT = os.path.dirname(os.path.abspath(__file__))

# ---------- パラメータ ----------
ANGLES   = [55, 60, 65, 70, 75, 80]
H        = np.array([4.0, 10.0])     # ピボット軸 (x, z)
PIN_R    = 2.3                        # ピン穴半径（モデルØ4.6 → 印刷で-0.2 → 実寸Ø4.4）
DEV_T    = 15.5                       # 端末最厚部（カバー込み）
DEV_LEN  = 162.0                      # 端末の高さ（カバー込み）
C0       = np.array([14.0, 2.0])      # 端末の背面・下端の角（ポケットの奥・底）

def u_of(deg):
    a = math.radians(deg)
    return np.array([-math.cos(a), math.sin(a)])
def n_of(deg):
    a = math.radians(deg)
    return np.array([math.sin(a), math.cos(a)])

# ---------- 検証: 背板前面と端末背面の間隔 ----------
print("angle | device-plane dist from H | gap vs plate front (+3.0)")
for deg in ANGLES:
    d = float((C0 - H) @ n_of(deg))
    print(f"  {deg}: d={d:5.2f}  gap={d - 3.0:5.2f}")

# ---------- 汎用: 耳切り法 + 押し出し ----------
def signed_area(poly):
    s = 0.0
    for i in range(len(poly)):
        x1, y1 = poly[i]; x2, y2 = poly[(i + 1) % len(poly)]
        s += x1 * y2 - x2 * y1
    return s / 2

def in_tri(p, a_, b_, c_):
    def cr(o, p1, p2):
        return (p1[0] - o[0]) * (p2[1] - o[1]) - (p1[1] - o[1]) * (p2[0] - o[0])
    return cr(a_, b_, p) > 1e-9 and cr(b_, c_, p) > 1e-9 and cr(c_, a_, p) > 1e-9

def triangulate(poly):
    idx = list(range(len(poly)))
    if signed_area(poly) < 0:
        idx.reverse()
    tris = []
    guard = 0
    while len(idx) > 3:
        guard += 1
        assert guard < 5000, "triangulation stuck"
        m = len(idx)
        found = False
        for k in range(m):
            i0, i1, i2 = idx[k - 1], idx[k], idx[(k + 1) % m]
            p0, p1, p2 = poly[i0], poly[i1], poly[i2]
            cross = (p1[0] - p0[0]) * (p2[1] - p1[1]) - (p1[1] - p0[1]) * (p2[0] - p1[0])
            if cross <= 0:
                continue
            if any(in_tri(poly[j], p0, p1, p2) for j in idx if j not in (i0, i1, i2)):
                continue
            tris.append((i0, i1, i2)); idx.pop(k); found = True; break
        assert found, "no ear"
    tris.append((idx[0], idx[1], idx[2]))
    return tris

def check_simple(poly, name):
    def seg(p1, p2, p3, p4):
        d1 = p2 - p1; d2 = p4 - p3
        den = d1[0] * d2[1] - d1[1] * d2[0]
        if abs(den) < 1e-12:
            return False
        t = ((p3[0] - p1[0]) * d2[1] - (p3[1] - p1[1]) * d2[0]) / den
        s = ((p3[0] - p1[0]) * d1[1] - (p3[1] - p1[1]) * d1[0]) / den
        return 0 < t < 1 and 0 < s < 1
    n = len(poly)
    for i in range(n):
        for j in range(i + 1, n):
            if j == i + 1 or (i == 0 and j == n - 1):
                continue
            assert not seg(poly[i], poly[(i + 1) % n], poly[j], poly[(j + 1) % n]), f"{name}: self-intersection"
    print(f"{name}: simple polygon OK ({n} pts)")

class Solid:
    def __init__(self):
        self.faces = []
    def add(self, t0, t1, t2, ref):
        t0, t1, t2 = np.asarray(t0, float), np.asarray(t1, float), np.asarray(t2, float)
        nrm = np.cross(t1 - t0, t2 - t0)
        if np.linalg.norm(nrm) < 1e-12:
            return
        mid = (t0 + t1 + t2) / 3
        if np.dot(nrm, mid - np.asarray(ref, float)) < 0:
            t1, t2 = t2, t1
            nrm = -nrm
        self.faces.append((t0, t1, t2, nrm / np.linalg.norm(nrm)))
    def merge(self, other):
        self.faces.extend(other.faces)
    def centroid(self):
        pts = np.array([f[i] for f in self.faces for i in range(3)])
        return pts.mean(axis=0)

def extrude(profile, y0, y1):
    """(x,z) ポリゴンを y0..y1 に押し出し。頂点は (x, y, z) で返す。"""
    tris = triangulate(profile)
    solid = Solid()
    cen = np.array([np.mean([p[0] for p in profile]), (y0 + y1) / 2, np.mean([p[1] for p in profile])])
    def V(p, y):
        return np.array([p[0], y, p[1]])
    for (i0, i1, i2) in tris:
        solid.add(V(profile[i0], y0), V(profile[i1], y0), V(profile[i2], y0), cen)
        solid.add(V(profile[i0], y1), V(profile[i1], y1), V(profile[i2], y1), cen)
    n = len(profile)
    for i in range(n):
        j = (i + 1) % n
        q = [V(profile[i], y0), V(profile[j], y0), V(profile[j], y1), V(profile[i], y1)]
        solid.add(q[0], q[1], q[2], cen)
        solid.add(q[0], q[2], q[3], cen)
    return solid

def ring(center_xz, r_out, r_in, y0, y1, nseg=28):
    """軸が y 方向の中空円筒（リング）。center_xz=(x,z)。"""
    cx, cz = center_xz
    solid = Solid()
    angs = [2 * math.pi * i / nseg for i in range(nseg)]
    def P(r, a, y):
        return np.array([cx + r * math.cos(a), y, cz + r * math.sin(a)])
    axis_pt = np.array([cx, (y0 + y1) / 2, cz])
    for i in range(nseg):
        a0, a1 = angs[i], angs[(i + 1) % nseg]
        mid_a = (a0 + a1) / 2
        out_ref = np.array([cx + 10 * math.cos(mid_a), (y0 + y1) / 2, cz + 10 * math.sin(mid_a)])
        # 外周（法線は中心から外向き = ref を外側に置く）
        solid.add(P(r_out, a0, y0), P(r_out, a1, y0), P(r_out, a1, y1), axis_pt)
        solid.add(P(r_out, a0, y0), P(r_out, a1, y1), P(r_out, a0, y1), axis_pt)
        # 内周（法線は軸向き = ref を外側に置く）
        solid.add(P(r_in, a0, y0), P(r_in, a1, y0), P(r_in, a1, y1), out_ref)
        solid.add(P(r_in, a0, y0), P(r_in, a1, y1), P(r_in, a0, y1), out_ref)
        # 端面リング（y0 側 / y1 側）
        solid.add(P(r_out, a0, y0), P(r_in, a0, y0), P(r_in, a1, y0), np.array([cx, y1 + 10, cz]))
        solid.add(P(r_out, a0, y0), P(r_in, a1, y0), P(r_out, a1, y0), np.array([cx, y1 + 10, cz]))
        solid.add(P(r_out, a0, y1), P(r_in, a0, y1), P(r_in, a1, y1), np.array([cx, y0 - 10, cz]))
        solid.add(P(r_out, a0, y1), P(r_in, a1, y1), P(r_out, a1, y1), np.array([cx, y0 - 10, cz]))
    return solid

def box(x0, x1, z0, z1, y0, y1):
    prof = [np.array([x0, z0]), np.array([x1, z0]), np.array([x1, z1]), np.array([x0, z1])]
    return extrude(prof, y0, y1)

def write_stl(solid, path, name):
    with open(path, "w") as f:
        f.write(f"solid {name}\n")
        for (t0, t1, t2, nrm) in solid.faces:
            f.write(f"  facet normal {nrm[0]:.6f} {nrm[1]:.6f} {nrm[2]:.6f}\n    outer loop\n")
            for t in (t0, t1, t2):
                f.write(f"      vertex {t[0]:.4f} {t[1]:.4f} {t[2]:.4f}\n")
            f.write("    endloop\n  endfacet\n")
        f.write(f"endsolid {name}\n")
    print(f"STL: {path} ({len(solid.faces)} facets)")

# ---------- 側面フレーム ----------
ARC_C = np.array([28.0, 10.2]); ARC_R = 8.2   # ストッパー受け面の弧（ポケット底に接し、上端 (36,12) を通る）
_a0 = math.degrees(math.atan2(1.8, 8.0))
arc_pts = [ARC_C + ARC_R * np.array([math.cos(math.radians(a)), math.sin(math.radians(a))])
           for a in [_a0, 0, -15, -30, -45, -60, -75, -90]]
foot = [np.array([-56.0, 0.0]), np.array([48.0, 0.0]), np.array([48.0, 12.0])] + arc_pts + \
       [np.array([14.0, 2.0]), np.array([14.0, 6.0]), np.array([-56.0, 6.0])]
stopper_prof = [np.array([28.0, 0.0]), np.array([48.0, 0.0]), np.array([48.0, 12.0])] + arc_pts
check_simple(foot, "foot")

def bump(t):
    return max(max(0.0, 1.0 - abs(t - k) / 3.2) ** 2 for k in ANGLES)
arc_pts = []
t = 86.0
while t >= 49.0:
    r = 61.5 - 3.9 * bump(t)
    arc_pts.append(H + r * u_of(t))
    t -= 0.75
tower = [np.array([-46.0, 6.0]), np.array([2.0, 6.0])] + arc_pts + [np.array([-46.0, 40.0])]
check_simple(tower, "tower")

side = extrude(foot, 0, 4)
side.merge(extrude(tower, 0, 4))
side.merge(ring((H[0], H[1]), 7.5, PIN_R, 0, 4))
write_stl(side, f"{OUT}/adj-side-frame.stl", "side_frame")

print("notch centers (pin rest position, radius 58 from H):")
for deg in ANGLES:
    p = H + 58 * u_of(deg)
    print(f"  {deg}: ({p[0]:6.2f}, {p[1]:6.2f})")

# ---------- クロス板（前リップ全幅＋ポケット底＋奥の段差＋後ろの連結） ----------
cross = extrude(stopper_prof, 4, 162)
cross.merge(box(14, 28, 0, 2, 4, 162))
cross.merge(box(12, 14, 0, 6, 4, 162))
cross.merge(box(-52, -44, 0, 6, 4, 162))
write_stl(cross, f"{OUT}/adj-cross-plates.stl", "cross_plates")

# ---------- ベース（側面フレーム×2＋クロス板を一体成形） ----------
base = extrude(foot, 0, 4); base.merge(extrude(tower, 0, 4)); base.merge(ring((H[0], H[1]), 7.5, PIN_R, 0, 4))
base.merge(extrude(foot, 162, 166)); base.merge(extrude(tower, 162, 166)); base.merge(ring((H[0], H[1]), 7.5, PIN_R, 162, 166))
base.merge(extrude(stopper_prof, 4, 162)); base.merge(box(14, 28, 0, 2, 4, 162))
base.merge(box(12, 14, 0, 6, 4, 162)); base.merge(box(-52, -44, 0, 6, 4, 162))
write_stl(base, f"{OUT}/adj-base.stl", "base")

# ---------- 背板（部品座標: x=s（軸からの距離）, z=w（前面+）） ----------
# パネルはピボット穴（原点の Ø4.4）を塞がないよう、穴の前後で2分割する
panel_prof_a = [np.array([2.2, -2.0]), np.array([105.0, -2.0]), np.array([105.0, 3.0]), np.array([2.2, 3.0])]
panel_prof_b = [np.array([-6.0, -2.0]), np.array([-2.2, -2.0]), np.array([-2.2, 3.0]), np.array([-6.0, 3.0])]
plate = extrude(panel_prof_a, 5, 161)
plate.merge(extrude(panel_prof_b, 5, 161))
plate.merge(ring((0.0, 0.0), 4.8, PIN_R, 10, 24))     # ピボット側ナックル
plate.merge(ring((0.0, 0.0), 4.8, PIN_R, 142, 156))   # 左右対称位置（10..24 の鏡像）
plate.merge(ring((59.7, -5.0), 5.5, PIN_R, 5, 17))    # ロック用ボス
plate.merge(ring((59.7, -5.0), 5.5, PIN_R, 149, 161))
write_stl(plate, f"{OUT}/adj-back-plate.stl", "back_plate")

# 背板だけのプレビュー（ピボット穴が貫通しているか確認用）
fig = plt.figure(figsize=(8, 5))
axp = fig.add_subplot(111, projection="3d")
polys = [[(t[0], t[1], t[2]) for t in (f_[0], f_[1], f_[2])] for f_ in plate.faces]
axp.add_collection3d(Poly3DCollection(polys, alpha=0.8, facecolor="#82e0aa", edgecolor="#1e8449", linewidths=0.25))
axp.set_xlim(-15, 115); axp.set_ylim(0, 166); axp.set_zlim(-14, 8)
axp.set_xlabel("s (from pivot)"); axp.set_ylabel("width"); axp.set_zlabel("w (front +)")
axp.set_title("Back plate (pivot knuckles at s=0)")
axp.view_init(elev=14, azim=-66)
fig.tight_layout()
fig.savefig(f"{OUT}/preview-plate.png", dpi=130)
print("preview-plate.png written")

# ---------- 印刷用ピン（短い版・左右分割、4本とも同一部品、全長30mm） ----------
def circle_prof(r, nseg=24):
    return [np.array([r * math.cos(2 * math.pi * i / nseg), r * math.sin(2 * math.pi * i / nseg)]) for i in range(nseg)]

pin = extrude(circle_prof(4.5), 0, 4)            # 頭
pin.merge(extrude(circle_prof(2.0), 4, 30))      # 軸（モデル Ø4.0 → 実寸 Ø4.2、先端まで同径。穴の実寸 Ø4.4 との隙間 0.2）
write_stl(pin, f"{OUT}/adj-pin.stl", "pin")

def shift(solid, dx, dy, dz):
    out = Solid()
    d = np.array([dx, dy, dz])
    for (t0, t1, t2, nrm) in solid.faces:
        out.faces.append((t0 + d, t1 + d, t2 + d, nrm))
    return out

def mirror_y(solid, center2):
    out = Solid()
    for (t0, t1, t2, nrm) in solid.faces:
        def M(p):
            return np.array([p[0], center2 - p[1], p[2]])
        nn = np.array([nrm[0], -nrm[1], nrm[2]])
        out.faces.append((M(t0), M(t2), M(t1), nn))
    return out

# ---------- プレビュー: 側面（60° / 75°） ----------
def plate_world(deg):
    u, n = u_of(deg), n_of(deg)
    corners = []
    for (s, w) in [(-6, -2), (105, -2), (105, 3), (-6, 3)]:
        corners.append(H + s * u + w * n)
    return corners

def device_world(deg):
    u = u_of(deg)
    vv = np.array([math.sin(math.radians(deg)), math.cos(math.radians(deg))])
    return [C0, C0 + DEV_LEN * u, C0 + DEV_LEN * u + DEV_T * vv, C0 + DEV_T * vv]

for deg in (60, 75):
    fig, ax = plt.subplots(figsize=(7, 6))
    for prof, col in ((foot, "#7fb3d5"), (tower, "#aed6f1")):
        cl = prof + [prof[0]]
        ax.fill([p[0] for p in cl], [p[1] for p in cl], color=col, alpha=0.75)
        ax.plot([p[0] for p in cl], [p[1] for p in cl], color="#2471a3", lw=1)
    ax.add_patch(plt.Circle((H[0], H[1]), 7.5, fill=False, color="#2471a3"))
    pw = plate_world(deg) + [plate_world(deg)[0]]
    ax.plot([p[0] for p in pw], [p[1] for p in pw], color="#1e8449", lw=2, label="back plate")
    dw = device_world(deg) + [device_world(deg)[0]]
    ax.plot([p[0] for p in dw], [p[1] for p in dw], color="#c0392b", lw=2, label="device (cover on)")
    notch = H + 58 * u_of(deg)
    ax.plot(notch[0], notch[1], "o", color="#7d3c98", ms=7)
    ax.annotate("lock pin", notch, textcoords="offset points", xytext=(6, 2), color="#7d3c98")
    ax.plot(H[0], H[1], "ko", ms=4)
    ax.set_xlabel("x: back -> front (mm)"); ax.set_ylabel("z: up (mm)")
    ax.set_title(f"Adjustable stand side view at {deg} deg")
    ax.set_aspect("equal"); ax.grid(True, alpha=0.3); ax.legend(loc="upper right")
    fig.tight_layout()
    fig.savefig(f"{OUT}/preview-adj-{deg}.png", dpi=130)
    print(f"preview-adj-{deg}.png written")

# ---------- プレビュー: 3D 組立（65°） ----------
deg = 65
u, n = u_of(deg), n_of(deg)
def xform(solid):
    out = Solid()
    for (t0, t1, t2, nrm) in solid.faces:
        def T(p):
            s_, y_, w_ = p[0], p[1], p[2]
            return np.array([H[0] + s_ * u[0] + w_ * n[0], y_, H[1] + s_ * u[1] + w_ * n[1]])
        out.faces.append((T(t0), T(t1), T(t2), nrm))
    return out

asm = Solid()
asm.merge(extrude(foot, 0, 4)); asm.merge(extrude(tower, 0, 4)); asm.merge(ring((H[0], H[1]), 7.5, PIN_R, 0, 4))
asm.merge(extrude(foot, 162, 166)); asm.merge(extrude(tower, 162, 166)); asm.merge(ring((H[0], H[1]), 7.5, PIN_R, 162, 166))
asm.merge(extrude(stopper_prof, 4, 162)); asm.merge(box(14, 28, 0, 2, 4, 162))
asm.merge(box(12, 14, 0, 6, 4, 162)); asm.merge(box(-52, -44, 0, 6, 4, 162))
asm.merge(xform(plate))
lock_c = H + 59.6 * u
pin_pivot = shift(pin, H[0], -4, H[1])
asm.merge(pin_pivot); asm.merge(mirror_y(pin_pivot, 166))
pin_lock = shift(pin, lock_c[0], -4, lock_c[1])
asm.merge(pin_lock); asm.merge(mirror_y(pin_lock, 166))
write_stl(asm, f"{OUT}/kobo-stand-adjustable.stl", "kobo_stand_adjustable")
fig = plt.figure(figsize=(8, 6))
ax3 = fig.add_subplot(111, projection="3d")
polys = [[(t[0], t[1], t[2]) for t in (f_[0], f_[1], f_[2])] for f_ in asm.faces]
ax3.add_collection3d(Poly3DCollection(polys, alpha=0.7, facecolor="#7fb3d5", edgecolor="#2471a3", linewidths=0.25))
ax3.set_xlim(-62, 55); ax3.set_ylim(0, 166); ax3.set_zlim(0, 110)
ax3.set_xlabel("front-back"); ax3.set_ylabel("width"); ax3.set_zlabel("up")
ax3.set_title("Adjustable stand assembly (65 deg)")
ax3.view_init(elev=16, azim=-52)
fig.tight_layout()
fig.savefig(f"{OUT}/preview-adj-3d.png", dpi=130)
print("preview-adj-3d.png written")
