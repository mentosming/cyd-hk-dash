# 外殼參數化編輯器（網頁 + 真 OpenSCAD）

瀏覽器裡面拉 slider → 跑**真 OpenSCAD（WebAssembly）**→ 精確幾何 + 直接下載 STL。
`../jc4827w543_case.scad` 係唯一幾何來源；網頁只係用 `-D` override 參數，所以**你喺網頁拉到嘅 = 打印出嚟嘅**。

## 點開

```bash
cd hardware/enclosure/web
./serve.sh            # 預設 port 8777；要改：./serve.sh 9000
```
瀏覽器開 **http://localhost:8777/web/**（wasm 要 http://，唔可以直接 file:// 打開）。

## 用法

- 左邊 slider 分組（顯示模組 / 外觀配合 / 殼身 / USB / SD / 磁貼 / 開關）。**拉完放手先 render**（~1.5–4s，真 CGAL）。
- 上面切 **front / back / assembled / demo**（demo = 連示意板睇裝落去嘅關係）。
- **下載 STL** → 切片打印。**複製參數** → 貼返入 `.scad` 頭部（或俾返 Claude）令改動變成新預設。
- 滑鼠拖 = 轉視角、滾輪 = 縮放。

## 檔案

| 檔 | 用途 |
|---|---|
| `index.html` / `app.js` | 網頁 + 邏輯 |
| `serve.sh` | 本地 server（由 enclosure 目錄開，令網頁攞到 .scad） |
| `vendor/openscad.*` | openscad-wasm 引擎（2022.03.20，7.7MB，跳過 fonts/mcad） |
| `vendor/three.min.js` 等 | Three.js r128 viewer（本地、離線可用） |

## 同步返 SCAD

網頁改嘅只係 session 狀態，唔會自動寫返 `.scad`。要令佢變成新預設：
1. 撳「複製參數」→ 貼返入 `jc4827w543_case.scad` 頭部對應變數，或
2. 直接話俾 Claude 你 set 咗咩數，佢改 `.scad`。

## 備註

- 引擎係 OpenSCAD 2022 build；本專案 SCAD 只用基本功能（hull / linear_extrude / cylinder / difference），完全支援。
- 冇網都用得（引擎同 viewer 全部喺 `vendor/` 本地）。
