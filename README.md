<div align="center">

<img src="docs/assets/logo.png" width="92" height="92" alt="Skypro Logo" />

# Skypro

**防止被 AI Computer Use 点击的软件检测 —— 全程无任何 Hook，更安全地使用 Computer Use**<br/>
*全程无任何 Hook · 零进程注入 · 免关 SIP · 纯内核虚拟 HID · Apple Silicon (`arm64`)*

[![macOS](https://img.shields.io/badge/macOS-13%20Ventura%20%7C%2014%20Sonoma%20%7C%2015%20Sequoia%2B-000000?logo=apple&logoColor=white)](#支持版本与环境要求)
[![Arch](https://img.shields.io/badge/架构-Apple%20Silicon%20(arm64)-2563EB)](#支持版本与环境要求)
[![Input](https://img.shields.io/badge/输入-DriverKit%20内核虚拟%20HID-0D9488)](#架构原理)
[![License](https://img.shields.io/badge/License-MIT-4F46E5)](LICENSE)

**简体中文** | [English](README.en.md)

</div>

---

## 架构原理

![Skypro 架构原理拆解 — 底层窗口镜像与内核虚拟 HID](docs/assets/architecture-exploded-zh.webp)

- **底层窗口镜像（左）**：E-Core 线程全局扫描 `sharingType = none` 窗口，通过 `SkyLight` 抓取像素并在其正下方渲染鼠标穿透的 `readOnly` 镜像窗（`NSWindowBelow`）；拖拽瞬间自动隐藏防露边，后台自动降帧省电。
- **内核虚拟 HID（右）**：P-Core 三层实时 EventTap 提前吞掉软件合成事件（含 `MouseMoved`），由 `SkyproHIDBridge` 交给 Apple 公证驱动 `Karabiner-DriverKit-VirtualHIDDevice v9.0.0` 在 `IOHID` 内核层原生产生硬件事件；真实物理键鼠走 `<100 ns` 快路径直通。

---

## 核心特性

- **防止被 Computer Use 点击的软件检测（全程无任何 Hook）**：软件点击与输入均在内核 `IOHID` 层原生生成，受保护窗口在系统边界底层镜像；**全程无任何 Hook、零进程注入、不改动目标应用、免关 SIP**，更安全地使用 AI Computer Use。
- **纯内核虚拟 HID 输入**：软件合成事件统一在 macOS `IOHID / DriverKit` 内核层原生重建为真实硬件事件，零应用层特征残留。
- **三道强制准入门槛**：启动自动校验**屏幕录制 + 辅助功能 + 内核虚拟 HID**，未全部就绪前锁定保护功能。
- **全路径 UUID 隔离**：除 `/Applications/Skypro.app` 外零固定路径：
  - 控制 Socket：`$TMPDIR/<uuid>.sock`（`0600`，首次启动随机生成并固定）
  - Bridge Socket：`/tmp/.<uuidv4>.sock`（`0600`，安装期随机生成并固定）
  - 应用日志：`~/Library/Logs/<uuid>/<uuid>.log`（`0700` / `0600`）
  - 系统支持目录、LaunchDaemon 与守护进程日志：安装期全 UUID 随机化
- **Swift (SwiftUI) + OC/C 混编架构**：原生 SwiftUI 状态栏极简面板 + 紧贴系统设置边框的「拖拽即授权」引导小窗，底层保持零开销 `-O3` C/OC 实时引擎。
- **离线内置公证驱动 & 一键卸载**：`Skypro.app/Contents/Resources/` 直接内置 Apple 公证 `Karabiner-DriverKit-VirtualHIDDevice-9.0.0.pkg`，全程免联网一键安装与零残留卸载。
- **内置独立测试工具（`SkyproTester.app`）**：在 Skypro 面板点击「**测试**」一键启动（也支持单独下载运行），默认开启防截屏（`sharingType = none`），实时捕获点击来源软件名 / PID 与 `f41 / f87 / f42 / f45`，支持实测截屏与模拟点击前后对比。
- **三重防卡键保护**：物理点击或按 `Esc` 立即复位；按键/鼠标空闲自动释放（1.5s / 3.0s）；退出同步硬件复位。

---

## 支持版本与环境要求

| 项目 | 要求 |
|---|---|
| **macOS 版本** | **macOS 13 Ventura / macOS 14 Sonoma / macOS 15 Sequoia 及以上** |
| **芯片架构** | **Apple Silicon (`arm64`)** — M1 / M2 / M3 / M4 |
| **SIP 状态** | **保持开启**（无需关闭 SIP） |
| **系统权限** | 屏幕录制 + 辅助功能 |
| **内核驱动** | [Karabiner-DriverKit-VirtualHIDDevice](https://github.com/pqrs-org/Karabiner-DriverKit-VirtualHIDDevice) v9.0.0（App 内置一键安装与卸载） |

---

## 快速使用

1. 前往 [Releases](https://github.com/tu95/Skypro/releases) 下载 **`Skypro-v0.0.3-macOS-arm64.zip`**（可选同时下载独立测试工具 **`SkyproTester-v0.0.3-macOS-arm64.zip`**），解压后拖入 `/Applications`。
2. 打开 `Skypro.app`，按提示授予**屏幕录制**与**辅助功能**权限，并点击「**一键安装**」内核虚拟 HID 驱动。
3. 在「**系统设置 → 通用 → 登录项与扩展 → 驱动程序扩展**」中启用驱动扩展即自动解锁。

若 ad-hoc 签名触发 macOS 安全提示：

```bash
xattr -cr /Applications/Skypro.app
```

### 一键完整卸载

打开 Skypro 面板，点击右下角「**⋯ → 一键卸载内核驱动…**」，或运行：

```bash
sudo /Applications/Skypro.app/Contents/Resources/uninstall_vhid.sh
```

---

## 构建与测试

```bash
./build.sh        # 同时编译 Skypro.app、SkyproTester.app 与 SkyproHIDBridge
make test         # 键位映射、Karabiner v9 回环、随机 Socket 与事件分类器单元测试
make e2e          # 32 项实机端到端测试（需先启动 SkyproTester.app）
```

---

## 后续规划

- [x] **Swift (SwiftUI) + OC/C 混编架构**：原生 SwiftUI 界面 + 零开销 C/OC 底层核心引擎。
- [x] **驱动离线内置打包**：`Skypro.app` 直接内置公证版 `Karabiner-DriverKit-VirtualHIDDevice-9.0.0.pkg`，免联网一键安装与卸载。
- [ ] **独立自研 Skypro DriverKit `.dext`**：获批 Apple `com.apple.developer.driverkit.family.hid.virtual.device` 权限后切换为完全自研内核扩展。

---

## 致谢与出处

Skypro 的内核虚拟 HID 能力内置并基于 **[Karabiner-DriverKit-VirtualHIDDevice](https://github.com/pqrs-org/Karabiner-DriverKit-VirtualHIDDevice)**（`v9.0.0`）实现。该 Apple 公证的开源 DriverKit 虚拟 HID 驱动由 **Fumihiko Takayama（[pqrs-org](https://github.com/pqrs-org)）** 开发并以 Public Domain 开源发布——谨向 Karabiner-Elements 团队致敬，让现代 macOS 无需关闭 SIP 也能原生构建内核级虚拟键鼠！

---

## 文档与协议

- [内核虚拟 HID 详解](docs/KERNEL_VHID.md) · [随机控制 Socket 接口](docs/CONTROL_API.md)
- 100% 本地运行，零数据上传。基于 [MIT](LICENSE) 协议开源。
