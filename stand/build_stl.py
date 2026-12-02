#!/usr/bin/env python3
"""Kobo Libra Colour スタンド: 断面ポリゴンの検証 + STL 生成 + プレビュー描画。
kobo-stand.scad と同じパラメータ・同じ計算で作る。OpenSCAD が無い環境での代替検証用。
"""
import math, os
import numpy as np
import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
from mpl_toolkits.mplot3d.art3d import Poly3DCollection

BASE = os.path.dirname(os.path.abspath(__file__))

# ---------- パラメータ（.scad と一致させる） ----------
device_t_max = 15.5
stand_width  = 160.0
slope_angle  = 70.0
back_height  = 100.0
slot_play    = 3.5
lip_rise     = 7.0
base_depth   = 78.0
front_h      = 12.0

a = math.radians(slope_angle)
u = np.array([-math.cos(a), math.sin(a)])   # 斜面を上る方向 (x, z)
v = np.array([ math.sin(a), math.cos(a)])   # 端末の底面方向

A = np.array([48.0, 8.0])
slot_len  = device_t_max + slot_play
B = A + slot_len * v
C = B + lip_rise * u
slope_top = A + ((back_height - A[1]) / math.sin(a)) * u

profile = [
    np.array([0.0, 0.0]),
    np.array([base_depth, 0.0]),
    np.array([base_depth, front_h]),
    C, B, A, slope_top,
    np.array([0.0, back_height]),
]

print("profile points (x, z):")
for p in profile:
    print(f"  ({p[0]:6.2f}, {p[1]:6.2f})")

# ---------- 検証 ----------
def seg_intersect(p1, p2, p3, p4):
    d1 = p2 - p1; d2 = p4 - p3
    den = d1[0] * d2[1] - d1[1] * d2[0]
    if abs(den) < 1e-12:
        return False
    t = ((p3[0] - p1[0]) * d2[1] - (p3[1] - p1[1]) * d2[0]) / den
    s = ((p3[0] - p1[0]) * d1[1] - (p3[1] - p1[1]) * d1[0]) / den
    return 0 < t < 1 and 0 < s < 1

n = len(profile)
simple = True
for i in range(n):
    for j in range(i + 1, n):
        if j == i + 1 or (i == 0 and j == n - 1):
            continue
        if seg_intersect(profile[i], profile[(i + 1) % n], profile[j], profile[(j + 1) % n]):
            simple = False
print("simple polygon:", simple)

slope_vec = slope_top - A
ang = math.degrees(math.atan2(slope_vec[1], -slope_vec[0]))
print(f"slope angle from horizontal (leaning back): {180 - ang:.1f} deg check -> {math.degrees(math.atan2(slope_vec[1], abs(slope_vec[0]))):.1f}")
print(f"slot clear width: {slot_len:.1f} mm (device max {device_t_max} + play {slot_play})")

# 端末（最厚部 15.5mm、高さ 162mm）を置いた状態
dev_len = 162.0
dev = [A, A + dev_len * u, A + dev_len * u + device_t_max * v, A + device_t_max * v]
com = A + (dev_len / 2) * u + (device_t_max / 2) * v
print(f"device CoM: x={com[0]:.1f} (base 0..{base_depth}), z={com[1]:.1f}")
print(f"device top:  x={dev[1][0]:.1f}, z={dev[1][1]:.1f}")
print(f"lip top reaches {lip_rise:.0f} mm along device front from its bottom corner")

# ---------- 耳切り法で三角形分割 ----------
def signed_area(poly):
    s = 0.0
    for i in range(len(poly)):
        x1, y1 = poly[i]; x2, y2 = poly[(i + 1) % len(poly)]
        s += x1 * y2 - x2 * y1
    return s / 2

def in_tri(p, a_, b_, c_):
    def cr(o, p1, p2):
        return (p1[0] - o[0]) * (p2[1] - o[1]) - (p1[1] - o[1]) * (p2[0] - o[0])
    d1 = cr(a_, b_, p); d2 = cr(b_, c_, p); d3 = cr(c_, a_, p)
    return (d1 > 1e-9 and d2 > 1e-9 and d3 > 1e-9)

def triangulate(poly):
    idx = list(range(len(poly)))
    if signed_area(poly) < 0:
        idx.reverse()
    tris = []
    guard = 0
    while len(idx) > 3:
        guard += 1
        assert guard < 1000
        m = len(idx)
        ear_found = False
        for k in range(m):
            i0, i1, i2 = idx[k - 1], idx[k], idx[(k + 1) % m]
            p0, p1, p2 = poly[i0], poly[i1], poly[i2]
            cross = (p1[0] - p0[0]) * (p2[1] - p1[1]) - (p1[1] - p0[1]) * (p2[0] - p1[0])
            if cross <= 0:
                continue
            if any(in_tri(poly[j], p0, p1, p2) for j in idx if j not in (i0, i1, i2)):
                continue
            tris.append((i0, i1, i2))
            idx.pop(k)
            ear_found = True
            break
        assert ear_found, "no ear found"
    tris.append((idx[0], idx[1], idx[2]))
    return tris

tris = triangulate(profile)
print(f"cap triangles: {len(tris)}")

# ---------- STL 生成（Y=幅方向に押し出し） ----------
def v3(p, y):
    return np.array([p[0], y, p[1]])

centroid = np.array([np.mean([p[0] for p in profile]), stand_width / 2, np.mean([p[1] for p in profile])])
faces = []

def add_tri(t0, t1, t2):
    nrm = np.cross(t1 - t0, t2 - t0)
    mid = (t0 + t1 + t2) / 3
    if np.dot(nrm, mid - centroid) < 0:
        t1, t2 = t2, t1
        nrm = -nrm
    faces.append((t0, t1, t2, nrm / (np.linalg.norm(nrm) + 1e-12)))

for (i0, i1, i2) in tris:
    add_tri(v3(profile[i0], 0), v3(profile[i1], 0), v3(profile[i2], 0))
    add_tri(v3(profile[i0], stand_width), v3(profile[i1], stand_width), v3(profile[i2], stand_width))
for i in range(n):
    j = (i + 1) % n
    q = [v3(profile[i], 0), v3(profile[j], 0), v3(profile[j], stand_width), v3(profile[i], stand_width)]
    add_tri(q[0], q[1], q[2])
    add_tri(q[0], q[2], q[3])

stl_path = os.path.join(BASE, "kobo-stand.stl")
with open(stl_path, "w") as f:
    f.write("solid kobo_stand\n")
    for (t0, t1, t2, nrm) in faces:
        f.write(f"  facet normal {nrm[0]:.6f} {nrm[1]:.6f} {nrm[2]:.6f}\n    outer loop\n")
        for t in (t0, t1, t2):
            f.write(f"      vertex {t[0]:.4f} {t[1]:.4f} {t[2]:.4f}\n")
        f.write("    endloop\n  endfacet\n")
    f.write("endsolid kobo_stand\n")
print(f"STL written: {stl_path} ({len(faces)} facets)")

# ---------- プレビュー1: 側面（スタンド＋端末） ----------
fig, ax = plt.subplots(figsize=(7, 6))
prof_closed = profile + [profile[0]]
ax.fill([p[0] for p in prof_closed], [p[1] for p in prof_closed], color="#7fb3d5", alpha=0.7, label="stand")
ax.plot([p[0] for p in prof_closed], [p[1] for p in prof_closed], color="#2471a3")
dev_closed = dev + [dev[0]]
ax.plot([p[0] for p in dev_closed], [p[1] for p in dev_closed], color="#c0392b", lw=2, label="device (cover on, 15.5mm)")
ax.plot(com[0], com[1], "o", color="#c0392b")
ax.annotate("CoM", (com[0], com[1]), textcoords="offset points", xytext=(6, 4), color="#c0392b")
ax.set_xlabel("x: back -> front (mm)")
ax.set_ylabel("z: up (mm)")
ax.set_title("Kobo stand side profile (slope 70 deg, slot 19 mm)")
ax.set_aspect("equal")
ax.grid(True, alpha=0.3)
ax.legend()
fig.tight_layout()
fig.savefig(os.path.join(BASE, "preview-profile.png"), dpi=130)
print("preview-profile.png written")

# ---------- プレビュー2: 3D ----------
fig = plt.figure(figsize=(7, 6))
ax3 = fig.add_subplot(111, projection="3d")
polys = [[(t[0], t[1], t[2]) for t in (f_[0], f_[1], f_[2])] for f_ in faces]
ax3.add_collection3d(Poly3DCollection(polys, alpha=0.75, facecolor="#7fb3d5", edgecolor="#2471a3", linewidths=0.3))
ax3.set_xlim(0, base_depth); ax3.set_ylim(0, stand_width); ax3.set_zlim(0, back_height)
ax3.set_xlabel("front-back"); ax3.set_ylabel("width"); ax3.set_zlabel("up")
ax3.set_title("Kobo stand 3D")
ax3.view_init(elev=18, azim=-58)
fig.tight_layout()
fig.savefig(os.path.join(BASE, "preview-3d.png"), dpi=130)
print("preview-3d.png written")
