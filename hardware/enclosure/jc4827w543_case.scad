// JC4827W543C 外殼 — Guition 4.3" ESP32-S3。web/ 開編輯器 (slider + 拖面)。
//  開放夾板 (style=open)：前板+後板+四角柱夾住 PCB，四邊全開冇側壁。
//  或封閉盒 (style=box)：加四邊側壁。窗四邊/板四邊/後腔 各自一參數 (每面可拖)。
//  座標：原點=PCB中心，Z=0=殼正面，+Z 向後。⚠=需卡尺確認。
// -----------------------------------------------------------------------------
//  ★ 最佳設定 (開放版 / 無外邊) — 已定案 baseline (下面預設值即係)：
//    style=open · 窗 106×67 (win 53/53/33.5/33.5) · 前板 2.6 · 後柱 4.5
//    玻璃陷 0.6 · 前插 M3×10 (沉頭前板→攻後柱) · 後面全平 (mag 熄) · 總厚 13.3mm
//    孔 112.6×62.1 (官方) · 板邊距 2.95 · 角柱 ⌀7
// =============================================================================

/* [檢視] */
part  = "front";  // 部件 [front, back, both, assembled, demo]
style = "open";   // 款式 [open:開放夾板, box:封閉盒, shell3:三邊薄殼]

/* [板 (實測/官方)] */
pcb_w   = 120.0;  // PCB 闊 [40:0.5:200]
pcb_h   = 70.2;   // PCB 高 [30:0.5:150]
pcb_t   = 1.6;    // PCB 厚 ⚠ [0.8:0.1:2.4]
hole_dx = 112.6;  // 安裝孔中心距 X [20:0.5:190]
hole_dy = 62.1;   // 安裝孔中心距 Y [20:0.5:140]
hole_d  = 3.2;    // 安裝孔徑 [2:0.1:5]

/* [顯示模組] */
va_w     = 95.04; // 可視區闊 [20:0.5:180]
va_h     = 53.86; // 可視區高 [15:0.5:130]
module_h = 4.0;   // PCB面→玻璃面 總高 ⚠ [1:0.1:12]
glass_thk= 0.5;   // 玻璃厚 [0.3:0.1:2]

/* [螢幕開窗 · 每邊距中心 (獨立拖)] */
win_xr = 53.0;    // 窗 右邊 [10:0.5:98]     (106 闊 → 左右各 53)
win_xl = 53.0;    // 窗 左邊 [10:0.5:98]
win_yt = 33.5;    // 窗 上邊 [8:0.5:68]      (67 高 → 上下各 33.5)
win_yb = 33.5;    // 窗 下邊 [8:0.5:68]

/* [板邊距 · PCB邊→板邊 (獨立拖)] */
mg_r = 2.95;      // 右邊距 [0.5:0.1:20]
mg_l = 2.95;      // 左邊距 [0.5:0.1:20]
mg_t = 2.95;      // 上邊距 [0.5:0.1:20]
mg_b = 2.95;      // 下邊距 [0.5:0.1:20]

/* [Z / 外觀 / 配合] */
recess   = 0.6;   // 玻璃陷入殼面 [0:0.1:4]
face_t   = 2.6;   // 前板厚 [0.6:0.1:5]
win_r    = 0.8;   // 開窗圓角 (直角=細值) [0:0.1:6]
wall     = 2.6;   // 側壁厚 (box 款用) [1.5:0.1:4]
back_cav = 4.5;   // 後腔深 = 後柱高 (板背→後板) ⚠ [3:0.5:25]
back_t   = 2.6;   // 後板厚 [1.5:0.1:5]
corner_r = 4.0;   // 外角圓角 [1:0.5:10]
pad_d    = 7.0;   // 角柱徑 [4:0.5:10]

/* [磁貼 (iRing 鐵片凹)] */
mag_enable = false; // 磁貼凹 (熄=後面全平)
mag_disc_d = 32.0; // 鐵片直徑 [15:0.5:45]
mag_recess = 0.8;  // 凹深 [0:0.1:2]
mag_hole   = false;// 中心穿線孔

/* [螺絲 (M3 由前插，攻入後柱；約 M3×12)] */
screw_free_d  = 3.3; // 通孔 [2.5:0.1:4]
screw_pilot_d = 2.5; // 前柱導孔 [2:0.1:3.5]
screw_head_d  = 6.0; // 沉頭孔 [4:0.1:8]
screw_head_h  = 2.4; // [1.5:0.1:4]

/* [shell3 三邊薄殼] */
wall_t   = 1.5;   // 殼壁厚 [0.8:0.1:3]
sd_gap_a = 36;    // SD 缺口 由右起 [0:1:110]
sd_gap_b = 53;    // SD 缺口 至 [0:1:110]

/* [box 款側壁開口] */
open_usb   = true; // USB 開口 (box 款)
usb_edge   = 0;    // USB 邊 [0:+X, 1:-X, 2:+Y, 3:-Y]
usb_pos    = 5.0;  // ⚠ [-40:0.5:40]
usb_open_w = 16.0; // [8:0.5:24]
usb_open_h = 9.0;  // [5:0.5:14]
usb_z_bias = 3.0;  // [-2:0.5:6]
open_sd    = true; // microSD 開口 (box 款)
sd_edge    = 3;    // SD 邊 [0:+X, 1:-X, 2:+Y, 3:-Y]
sd_pos     = -22.0;// ⚠ [-40:0.5:40]
sd_open_w  = 15.0; // [8:0.5:20]
sd_open_h  = 3.5;  // [2:0.5:6]
sd_z_bias  = 1.5;  // [-2:0.5:4]

// =============================================================================
$fn = 56;
ox_r=pcb_w/2+mg_r; ox_l=pcb_w/2+mg_l; oy_t=pcb_h/2+mg_t; oy_b=pcb_h/2+mg_b;
ix_r=ox_r-wall; ix_l=ox_l-wall; iy_t=oy_t-wall; iy_b=oy_b-wall;
z_glass=recess; z_pcb_front=recess+module_h; z_pcb_back=z_pcb_front+pcb_t;
z_walltop=z_pcb_back+back_cav; front_h=z_walltop; total_h=front_h+back_t;
cin=max(0.1, corner_r-wall);
is_box = (style=="box");
is_shell3 = (style=="shell3");
hole_pts=[ for(sx=[-1,1],sy=[-1,1]) [sx*hole_dx/2, sy*hole_dy/2] ];

module rrect2(x0,x1,y0,y1,r){ hull(){
  translate([x0+r,y0+r]) circle(r); translate([x1-r,y0+r]) circle(r);
  translate([x0+r,y1-r]) circle(r); translate([x1-r,y1-r]) circle(r); } }
module prism2(x0,x1,y0,y1,r,z0,z1){ translate([0,0,z0]) linear_extrude(z1-z0) rrect2(x0,x1,y0,y1,r); }

module edge_cut(edge,pos,z,ow,oh){ d=wall*2+6;
  if(edge==0) translate([ox_r, pos, z]) cube([d,ow,oh],center=true);
  if(edge==1) translate([-ox_l,pos, z]) cube([d,ow,oh],center=true);
  if(edge==2) translate([pos, oy_t, z]) cube([ow,d,oh],center=true);
  if(edge==3) translate([pos,-oy_b, z]) cube([ow,d,oh],center=true);
}

// shell3 三邊薄殼：貼板邊向內 wall_t 厚，Z=0→壁頂。+X(USB)全開、-Y(SD)留缺口。
module walls3(){
  difference(){
    difference(){
      prism2(-ox_l, ox_r, -oy_b, oy_t, corner_r, 0, z_walltop);                                  // 外
      prism2(-ox_l+wall_t, ox_r+2, -oy_b+wall_t, oy_t-wall_t, max(0.1,corner_r-wall_t), -1, z_walltop+1); // 內腔 (+X 開)
    }
    translate([ox_r-sd_gap_b, -oy_b-1, -1]) cube([sd_gap_b-sd_gap_a, wall_t+2, z_walltop+2]);      // SD 缺口 (由右起 a→b)
  }
}

// 前角柱：前板背 → PCB 正面，托住板。M3 由前插穿 (通孔)
module front_pad(px,py){ difference(){
  translate([px,py,face_t]) cylinder(d=pad_d, h=z_pcb_front-face_t, $fn=40);
  translate([px,py,face_t-0.01]) cylinder(d=screw_free_d, h=z_pcb_front, $fn=32); } }

module front_part(){
  difference(){
    union(){
      prism2(-ox_l,ox_r,-oy_b,oy_t, corner_r, 0, face_t);                        // 前板 (兩款都有)
      if(is_box) prism2(-ox_l,ox_r,-oy_b,oy_t, corner_r, face_t, front_h);       // box 側壁
    }
    if(is_box) prism2(-ix_l,ix_r,-iy_b,iy_t, cin, face_t, front_h+1);            // box 內腔
    translate([0,0,-1]) linear_extrude(face_t+2) rrect2(-win_xl,win_xr,-win_yb,win_yt, win_r); // 窗
    for(p=hole_pts) translate([p[0],p[1],0]){                                    // M3 前插：沉頭 + 通孔
      translate([0,0,-0.01]) cylinder(d1=screw_head_d, d2=screw_free_d, h=(screw_head_d-screw_free_d)/2+0.01, $fn=48);
      translate([0,0,-1]) cylinder(d=screw_free_d, h=face_t+2, $fn=32); }
    if(is_box && open_usb) edge_cut(usb_edge, usb_pos, z_pcb_back+usb_z_bias, usb_open_w, usb_open_h);
    if(is_box && open_sd)  edge_cut(sd_edge,  sd_pos,  z_pcb_back+sd_z_bias,  sd_open_w, sd_open_h);
  }
  for(p=hole_pts) front_pad(p[0],p[1]);
  if(is_shell3) walls3();                                                       // 三邊薄殼
}

module back_part(){
  difference(){
    union(){
      prism2(-ox_l,ox_r,-oy_b,oy_t, corner_r, z_walltop, total_h);              // 後板 (兩款都有)
      if(is_box) translate([0,0,z_walltop-2]) difference(){                     // box 防塵唇
        prism2(-ix_l+0.25,ix_r-0.25,-iy_b+0.25,iy_t-0.25, cin, 0, 2);
        prism2(-ix_l+1.75,ix_r-1.75,-iy_b+1.75,iy_t-1.75, cin, -1, 3); }
      for(p=hole_pts) translate([p[0],p[1],z_pcb_back]) cylinder(d=pad_d, h=z_walltop-z_pcb_back, $fn=40); // 後夾柱
    }
    for(p=hole_pts) translate([p[0],p[1],z_pcb_back-0.5])                       // 自攻導孔 (前插 M3 咬呢度)
      cylinder(d=screw_pilot_d, h=z_walltop-z_pcb_back+1, $fn=32);
    if(mag_enable) translate([0,0,total_h-mag_recess]) cylinder(d=mag_disc_d, h=mag_recess+1, $fn=96);
    if(mag_enable&&mag_hole) translate([0,0,-1]) cylinder(d=8, h=total_h+2, $fn=48);
  }
}

module demo_board(){
  color("#0b6b4f") prism2(-pcb_w/2,pcb_w/2,-pcb_h/2,pcb_h/2, 2, z_pcb_front, z_pcb_back);
  color("#9aa0a6") prism2(-win_xl+1,win_xr-1,-win_yb+1,win_yt-1, 1, z_glass+glass_thk, z_pcb_front);
  color("#101418") prism2(-win_xl,win_xr,-win_yb,win_yt, win_r, z_glass, z_glass+glass_thk);
}

if(part=="front") front_part();
else if(part=="back") back_part();
else if(part=="both"){ front_part(); translate([0,(oy_t+oy_b)+8,total_h]) rotate([180,0,0]) back_part(); }
else if(part=="assembled"){ color("#2b2b2b") front_part(); color("#18AD8E",0.9) back_part(); }
else if(part=="demo"){ color("#33373b",0.85) front_part(); demo_board(); color("#18AD8E",0.5) back_part(); }
