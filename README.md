# Cedryu OS

Cedryu OS 是一個基於 **Buildroot** 建置的極簡 Linux 桌面作業系統，核心採用純 Rust 撰寫的獨立 Wayland 合成器 **`cedryu-comp`**（基於 Smithay 與 GLES2/3），搭配輕量級 C / Cairo 原生桌面元件 **`cedryu-shell-bar`**（頂部狀態列與懸浮 Dock）。

---

## 核心特色（v0.5.0）

* **裸機 DRM/KMS ＋ `libseat` 獨立合成器（`cedryu-comp`）**：不依賴外部視窗管理員，支援 VirtIO-GPU (VirGL 3D) 裸機直開與 `winit` 巢狀開發模式。
* **即時 GPU Dual-Kawase 毛玻璃管線**：自研 GLSL ES 2.0/3.0 四段式渲染管線（5-tap Downsample / 8-tap Tent Upsample），支援 `Alt + B` 免重啟即時開關與異常自動降級平面合成。
* **SDF 抗鋸齒圓角玻璃 SSD**：`12px` 圓角毛玻璃視窗底襯、柔和外陰影、`32px` 磨砂標題列、`1px` 微光邊框與紅／黃／綠圓形視窗控制按鈕。
* **Alpha 遮罩圖層穿透模糊**：支援 `wlr-layer-shell`（`Top` 頂列／懸浮 Dock 與 `Overlay` Spotlight），只在實際繪製的膠囊／卡片區域套用即時背景模糊，透明留白處保持完全銳利。
* **動態懸浮 Dock 與最小化視窗還原**：透過輕量本機 IPC（`cedryu-minimized.tsv` ＋ `UnixDatagram` socket `cedryu-ipc.sock`）即時同步已最小化視窗清單，Dock 會自動水平延展顯示縮圖與琥珀色指示點，懸停顯示視窗標題、點擊即可精準還原並置頂聚焦。

---

## 專案結構

```text
Cedryu-OS/
├── rust/
│   └── cedryu-comp/          # 純 Rust Wayland 合成器（Smithay + GLES2/3）
│       └── src/
│           ├── main.rs       # 進入點、事件迴圈與自動啟動桌面工作階段
│           ├── udev.rs       # 裸機 DRM/KMS + libseat 後端
│           ├── winit.rs      # 巢狀視窗開發除錯後端
│           ├── shaders.rs    # Dual-Kawase / SDF 圓角玻璃 / Alpha 遮罩 GLSL 著色器
│           ├── blur.rs       # 離屏 FBO 金字塔與多層即時毛玻璃合成引擎
│           ├── ssd.rs        # Server-Side Decorations 幾何與點擊判定
│           ├── input.rs      # 鍵盤快捷鍵、相對/絕對滑鼠與 Layer 優先點擊轉送
│           ├── state.rs      # 視窗狀態、最小化清單與 UnixDatagram Dock IPC
│           └── render.rs     # 平面降級合成與軟體游標元素
├── c/
│   └── cedryu-shell-bar/     # 輕量 C + Cairo/Pango 頂部狀態列與動態懸浮 Dock
├── overlay/                  # RootFS 覆蓋層（系統設定、foot、session 腳本與執行檔）
├── br2-external/             # Buildroot 外部套件與映像設定
└── run-cedryu-hd.sh          # QEMU (VirGL 3D / SDL) 快速啟動腳本
```

---

## 快捷鍵與操作

| 快捷鍵 / 操作 | 功能 |
| :--- | :--- |
| `Alt + Space` / `Super + Space` | 開啟 Spotlight 應用程式啟動器 |
| `Alt + Enter` / `Super + Enter` | 開啟終端機（`foot`） |
| `Alt + C` | 開啟 Cedryu 控制中心 |
| `Alt + M` | 最小化目前視窗至底部 Dock |
| `Alt + Shift + M` / `Alt + Tab` | 還原最近最小化的視窗或切換視窗焦點 |
| 桌面空白處按滑鼠右鍵 | 快速還原最近最小化的視窗 |
| 點擊 Dock 最小化縮圖 | 精準還原指定的最小化視窗 |
| `Alt + Q` / `Alt + F4` | 關閉目前視窗 |
| `Alt + B` | 即時開關 Dual-Kawase GPU 毛玻璃（A/B 對照） |
| `Alt + Shift + E` | 結束合成器工作階段 |

---

## 執行時期環境變數

| 變數 | 預設值 | 說明 |
| :--- | :--- | :--- |
| `CEDRYU_BLUR` | `1` | 設為 `0` 關閉 GPU 模糊，退回平面合成 |
| `CEDRYU_BLUR_PASSES` | `3` | Dual-Kawase 模糊金字塔層數（範圍 `1..=5`） |
| `CEDRYU_BLUR_OFFSET` | `2.0` | 模糊採樣偏移半徑（範圍 `0.5..=6.0`） |
| `CEDRYU_BLUR_FLIP_Y` | `0` | 設為 `1` 翻轉 SDF 標題列 Y 軸座標 |

---

## 快速啟動（QEMU + VirGL 3D）

```bash
CEDRYU_UI=sdl ./run-cedryu-hd.sh
```

映像檔（`rootfs.erofs`）與預編譯執行檔可於本倉庫的 [Releases](../../releases) 頁面下載。

---

## 開發里程碑

* **Phase 1**：`cedryu-comp` 基礎 Wayland 合成器與 SSD 視窗裝飾。
* **Phase 2**：裸機 DRM/KMS + `libseat` 獨立啟動、`wlr-layer-shell` 頂列與懸浮 Dock 整合。
* **Phase 3（v0.5.0）**：GLSL Dual-Kawase 即時 GPU 毛玻璃、SDF 圓角紅黃綠按鈕、全套快捷鍵與底部 Dock 動態最小化視窗還原。
