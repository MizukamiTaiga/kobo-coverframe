// Kobo Libra Colour スタンド v2（角度調整式・デッキチェア式）
// 角度は 55〜80° を 5°刻み 6段階。側面フレーム上縁の刻み（ノッチ）に
// ロックピンを落として固定する。
// 部品: base（側面フレーム＋クロス板を一体成形）/ plate（背板）/ pin（短いピン ×4）
// ピンは左右分割（ピボット左右・ロック左右で全て同一部品、全長 30mm）。
// 寸法は印刷収縮・膨張の補正込み（外形 +0.2 / 穴 -0.2 前提）:
//   穴はモデル Ø4.6 → 実寸 Ø4.4、ピンの軸はモデル Ø4.0 → 実寸 Ø4.2（先端まで同径）。
//   嵌合の隙間は実寸で 0.2mm（これがないと印刷物同士は入らない、という本人の経験則）。
// 金属の M4 ボルト（実寸 Ø4.0）でも同じ穴が使える。
// 座標: X=前方向, Y=幅方向, Z=上。背板のピボット軸 H=(4, 10)。
// 実測（2026-11-27）: 端末＋カバー厚さ最厚部 15.5mm、高さ 162mm。

part = "assembly";      // "assembly" / "base" / "plate" / "pin"
show_angle = 65;        // assembly 表示時の角度

angles = [55, 60, 65, 70, 75, 80];
H = [4, 10];
pin_r = 2.3;            // ピン穴半径（モデル Ø4.6 → 実寸 Ø4.4）

// (x, 上) の断面を Y 方向 y0..y1 に押し出す
module profile_prism(profile, y0, y1) {
    translate([0, y1, 0]) rotate([90, 0, 0])
        linear_extrude(y1 - y0) polygon(profile);
}

// Y 軸方向の中空円筒（リング）。center=(x, 上)
module ring_y(center, r_out, r_in, y0, y1) {
    translate([center[0], (y0 + y1) / 2, center[1]]) rotate([90, 0, 0])
        difference() {
            cylinder(h = y1 - y0, r = r_out, center = true, $fn = 36);
            cylinder(h = y1 - y0 + 2, r = r_in, center = true, $fn = 24);
        }
}

// ---------- 側面フレーム ----------
function bump(t) = max([for (k = angles) pow(max(0, 1 - abs(t - k) / 3.2), 2)]);
foot = [[-56, 0], [48, 0], [48, 12], [36, 12], [36.2, 10.2], [35.92, 8.08], [35.1, 6.1], [33.8, 4.4], [32.1, 3.1], [30.12, 2.28], [28, 2], [14, 2], [14, 6], [-56, 6]];
tower = concat([[-46, 6], [2, 6]],
               [for (t = [86 : -0.75 : 49]) H + (61.5 - 3.9 * bump(t)) * [-cos(t), sin(t)]],
               [[-46, 40]]);

module side_frame(y0) {
    profile_prism(foot, y0, y0 + 4);
    profile_prism(tower, y0, y0 + 4);
    ring_y(H, 7.5, pin_r, y0, y0 + 4);
}

// ---------- 背板（ローカル座標: X=s（軸からの距離）, Z=-w（前面が -Z 側）） ----------
module back_plate() {
    // 本体: s=-6..105, 厚さ 5（前面 w=+3 / 背面 w=-2 を Z 反転して配置）
    // ピボット穴（原点 Ø4.4）をパネルが塞がないよう、前後2分割
    profile_prism([[2.2, 2], [105, 2], [105, -3], [2.2, -3]], 5, 161);
    profile_prism([[-6, 2], [-2.2, 2], [-2.2, -3], [-6, -3]], 5, 161);
    ring_y([0, 0], 4.8, pin_r, 10, 24);        // ピボット側ナックル
    ring_y([0, 0], 4.8, pin_r, 142, 156);      // 左右対称位置
    ring_y([59.7, 5], 5.5, pin_r, 5, 17);      // ロック用ボス（背面側）
    ring_y([59.7, 5], 5.5, pin_r, 149, 161);
}

// ---------- クロス板 ----------
module cross_plates() {
    // ストッパー（受け面は R8.2 の弧、ポケット底から高さ10mm）
    profile_prism([[28, 0], [48, 0], [48, 12], [36, 12], [36.2, 10.2], [35.92, 8.08], [35.1, 6.1], [33.8, 4.4], [32.1, 3.1], [30.12, 2.28], [28, 2]], 4, 162);
    translate([14, 4, 0]) cube([14, 158, 2]);   // ポケット底（端末の下端がはまる）
    translate([12, 4, 0]) cube([2, 158, 6]);    // 奥の段差
    translate([-52, 4, 0]) cube([8, 158, 6]);   // 後ろの連結
}

// ---------- 印刷用ピン（短い版・全長30mm、Z方向に立てて定義し配置時に倒す） ----------
module pin() {
    cylinder(h = 4, r = 4.5, $fn = 28);                        // 頭
    translate([0, 0, 4])  cylinder(h = 26, r = 2.0, $fn = 24); // 軸（モデル Ø4.0 → 実寸 Ø4.2、先端まで同径）
}

// ---------- 配置 ----------
module base() {
    side_frame(0);
    side_frame(162);
    cross_plates();
}

if (part == "base") {
    base();
} else if (part == "plate") {
    back_plate();
} else if (part == "pin") {
    pin();
} else {
    base();
    // 背板を show_angle で配置
    translate([H[0], 0, H[1]]) rotate([0, 180 + show_angle, 0]) back_plate();
    // ピン（短い版 ×4、左右から差す）
    translate([H[0], -4, H[1]]) rotate([-90, 0, 0]) pin();
    translate([H[0], 170, H[1]]) rotate([90, 0, 0]) pin();
    lock_c = H + 59.6 * [-cos(show_angle), sin(show_angle)];
    translate([lock_c[0], -4, lock_c[1]]) rotate([-90, 0, 0]) pin();
    translate([lock_c[0], 170, lock_c[1]]) rotate([90, 0, 0]) pin();
}
