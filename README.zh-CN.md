<div align="center">

# SkyPro

### 你的 macOS 应用以为防截屏、反合成输入万无一失？<br/>SkyPro 直接在系统内核边界双杀——零注入、零 Hook、免关 SIP！

**纯内核 DriverKit 虚拟 HID · 底层 SkyLight 窗口镜像 · 全路径 UUID 隔离**<br/>
*不改目标程序 · 不注动态库 · 不关 SIP · 专为 Apple Silicon (`arm64`) 打造*

[![Platform](https://img.shields.io/badge/macOS-13%2B%20Apple%20Silicon-000000?logo=apple&logoColor=white)](#系统要求)
[![Input](https://img.shields.io/badge/输入引擎-DriverKit%20内核虚拟%20HID-0D9488)](#架构原理)
[![SIP](https://img.shields.io/badge/SIP-无需关闭%20SIP-2563EB)](#系统要求)
[![IPC](https://img.shields.io/badge/IPC-全路径%20UUID%20隔离-EA580C)](#全路径-uuid-隔离--零固定特征残留)
[![License](https://img.shields.io/badge/License-MIT-4F46E5)](LICENSE)

[English](README.md) | **简体中文**

</div>

---

> **一句话看懂 SkyPro**：原生开源 macOS 系统边界工具，**零进程注入、零内存 Hook、无需关闭 SIP**，直接在操作系统底层同时解决两大难题：
> 1. **防截屏窗口可见**：通过 `SkyLight` 在 `sharingType = none` 窗口正下方维护同层镜像窗，让 `ScreenCaptureKit` / `screencapture` 正常读取画面。
> 2. **纯内核虚拟 HID 输入**：彻底移除用户态改写，直接经 Apple 公证 **DriverKit 内核虚拟 HID** 原生产生真实硬件键鼠事件。

---

## 架构原理

![SkyPro 架构原理拆解 — 底层窗口镜像与内核虚拟 HID](docs/assets/architecture-exploded-zh.webp)

两条完全独立的系统底层管线，绕开应用层对抗：

- **底层窗口镜像（左）**：能效核（E-Core）线程自动扫描 `sharingType = none` 窗口，经 `SkyLight` 读取像素并在其正下方渲染鼠标穿透的 `readOnly` 镜像窗（`NSWindowBelow`）；拖拽瞬间自动隐藏防露边，后台自动降帧省电。
- **内核虚拟 HID 输入（右）**：P-Core 三层实时 EventTap 提前吞掉软件合成事件（含 `MouseMoved`），由 `SkyProHIDBridge` 交给 Apple 公证驱动 **Karabiner-DriverKit-VirtualHIDDevice v9.0.0** 在 `IOHID` 内核层原生产生真实硬件事件，自然通过应用层 `f41 / f87 / f42 / f45` 校验；真实物理硬件事件走 <100 ns 快路径零感放行。

---

## 方案降维对比

| 能力维度 | 传统 Dylib 注入 / Hook | 用户态 `CGEvent` 字段改写 | **SkyPro（内核边界原生方案）** |
|---|---|---|---|
| **是否修改目标应用 / 内存？** | 是（破坏签名、极易崩溃） | 否 | **否（100% 外部无侵入）** |
| **是否需要关闭 SIP？** | 通常需要 | 否 | **否（Apple 公证 DriverKit）** |
| **输入是否由内核 `IOHID` 原生产生？** | 否 | 否（仍留事件层特征） | **是（真实内核级虚拟 USB HID）** |
| **解决 `sharingType = none` 截屏黑屏？** | 需逐 App 逆向 Hook | 否 | **是（全局通用底层镜像窗）** |
| **物理鼠标延迟** | 不稳定 | 未优化会掉帧 | **<100 ns 硬件直通快路径** |
| **是否在 `/tmp` 留固定 Socket 特征？** | 经常残留 | 经常残留 | **零残留（每次启动全随机 IPC）** |
| **是否支持干净一键卸载？** | 手动清理困难 | — | **内置图形界面 + CLI 完整一键卸载** |

---

## 强制三项准入闸门（缺一不可，绝不静默降级）

为杜绝「以为开了保护、其实降级留特征」的隐患，SkyPro 启动时**主动请求权限并强制校验全部 3 项条件**，少任何一项都会锁定主面板并暂停拦截与镜像：

1. **屏幕录制权限**：用于 `SkyLight` 抓取防截屏窗口像素。
2. **辅助功能权限**：用于 P-Core Mach 实时 `CGEventTap` 拦截合成事件。
3. **内核虚拟 HID 驱动就绪**：Karabiner DriverKit v9.0.0 已安装、已在系统设置启用且虚拟键盘与虚拟指针均已上线。

运行中如权限被撤销或内核驱动被卸载，SkyPro 会立即自动清空镜像、关闭 Tap 并重新锁定到授权引导页。

---

## 全路径 UUID 隔离 & 零固定特征残留

除 `/Applications/SkyPro.app` 本体外，**所有安装期与运行期路径全部采用 macOS 风格全 UUID 随机隔离**，防止第三方进程按固定路径扫描或窃取日志：

- **控制 Socket（每次启动随机 UUID）**：每次启动在当前用户私有 `$TMPDIR` 下生成 `<uuid>.sock`（权限 `0600`），退出自动删除。本机脚本通过 `defaults` 获取实时路径：
  ```bash
  SOCK="$(defaults read com.skypro.app SDControlSocketPath)"
  echo '{"cmd":"status"}' | nc -U "$SOCK"
  ```
- **应用日志（UUID 隔离）**：落盘至 `~/Library/Logs/<uuid>/<uuid>.log`（目录 `0700`、文件 `0600`）。
- **系统服务、桥接二进制与守护进程日志（安装期全 UUID）**：`scripts/install_vhid.sh` 安装时动态生成随机 UUID 目录 `/Library/Application Support/<uuid>/<uuid>`、`/Library/Logs/<uuid>/<uuid>.log`（`0700`）与 `/Library/LaunchDaemons/com.local.<uuid>.plist`。
- **内核桥接 Socket（每次启动随机 UUIDv4）**：`SkyProHIDBridge` 每次启动生成 `/tmp/.<uuidv4>.sock`，退出自动销毁。`/tmp` 零固定文件名。

完整 JSON 控制命令见 [docs/CONTROL_API.md](docs/CONTROL_API.md)。

---

## 系统要求

- **设备 / 系统**：Apple Silicon Mac（`arm64`），**macOS 13.0 Ventura 及以上**
- **系统权限**：**屏幕录制** + **辅助功能**（首次启动自动弹窗引导）
- **内核驱动**：[Karabiner-DriverKit-VirtualHIDDevice](https://github.com/pqrs-org/Karabiner-DriverKit-VirtualHIDDevice) v9.0.0 —— **App 内置一键安装与一键完整卸载（全程无需关闭 SIP）**

---

## 构建、安装与一键完整卸载

### 本地源码构建

```bash
./build.sh
# 或
make
```

构建生成 `SkyPro.app`（已内嵌 `SkyProHIDBridge`、安装/卸载脚本、LaunchDaemon plist 与文档）和独立的 `SkyProHIDBridge`。默认使用 ad-hoc 签名（`-`），如需使用本机 Apple 开发者证书：

```bash
CODESIGN_ID="Developer ID Application: Your Name (TEAMID)" ./build.sh
```

### 快速上手

1. 启动 `SkyPro.app`，按自动弹窗授予**屏幕录制**与**辅助功能**权限。
2. 在启动引导页点击「**一键安装**」（或手动执行 `sudo ./scripts/install_vhid.sh`）。
3. 在「**系统设置 → 通用 → 登录项与扩展 → 驱动程序扩展**」中启用 Karabiner VirtualHIDDevice。
4. 三项全部变绿后自动解锁主控制面板！

### 一键完整卸载（零残留）

随时可以在菜单栏或右下角 `···` 菜单点击「**一键卸载内核虚拟 HID 驱动…**」，或在终端运行：

```bash
sudo ./scripts/uninstall_vhid.sh
```

脚本会完整停用 DriverKit 系统扩展、停止并删除所有随机 UUID 与历史 LaunchDaemon、清理全部 UUID 支持/日志目录与 Karabiner DriverKit 文件，并清除安装包记录。

---

## 自动化测试

### 协议单元测试 & 随机化 Socket 回路测试
验证 macOS `CGKeyCode` → USB HID Usage Page `0x07` 键码映射、`SkyProHIDBridge` ↔ Mock Karabiner v9 实时协议通信，以及**每次启动生成不同随机 Socket 路径并在退出时彻底清理**：

```bash
make test
```

### 32 项内核虚拟 HID 端到端测试
自动发现 SkyPro 本次启动的随机控制 Socket，全覆盖 4 条 `CGEvent` 注入路径（`HID` / `Session` / `AnnotatedSession` / `PostToPid`）、4 种 `CGEventSourceStateID`、点击/双击/右中键/拖拽/滚轮、修饰键/快捷键、中文/Unicode/Emoji、`NX_SYSDEFINED`、防粘连看门狗与 Session 隧道：

```bash
# 先启动配套测试靶子（https://github.com/tu95/skydriver-test-demo）
make e2e
```

---

## 目录结构

```text
.
├── build.sh                         # 一键构建、打包与签名脚本
├── Makefile                         # 快捷入口：build / test / e2e / clean
├── src/
│   ├── common/
│   │   ├── sd_vhid_proto.h          # Karabiner v9 与 SkyProHIDBridge 协议定义
│   │   └── sd_hid_keymap.h          # macOS CGKeyCode -> USB HID Usage Page 0x07
│   ├── app/
│   │   ├── main.m                   # 进程入口、信号处理与 --e2e-test 调度
│   │   ├── sd_state.[hm]            # 原子运行态、~/Library/Logs 日志与 RT 线程调度
│   │   ├── sd_skylight.[hm]         # 线程安全的 SkyLight 私有 API 封装
│   │   ├── sd_mirror.[hm]           # 底层镜像窗口管理与 E-Core 自适应捕获循环
│   │   ├── sd_vhid_client.[hm]      # 动态随机端点 Bridge 客户端与 IOKit 虚拟设备发现
│   │   ├── sd_hid_relay.[hm]        # 异步 HID 转发线程、拖拽收敛与防粘连看门狗
│   │   ├── sd_event_tap.[hm]        # P-Core 实时 CGEventTap（纯内核虚拟 HID）
│   │   ├── sd_control_socket.[hm]   # 每次启动随机化的本地 JSON 控制接口
│   │   ├── sd_ui_views.[hm]         # 原生浅/深色自适应 UI 组件
│   │   └── sd_app_delegate.[hm]     # 三项强制准入引导、主面板、一键安装与一键卸载
│   └── bridge/
│       └── SkyProHIDBridge.c        # 每次启动随机化 Socket 的 root LaunchDaemon 桥接进程
├── resources/
│   ├── Info.plist                   # com.skypro.app Bundle 配置
│   └── AppIcon.icns                 # 飞行员小飞机矢量图标
├── scripts/
│   ├── install_vhid.sh              # 一键安装内核虚拟 HID 与全 UUID 后台服务
│   ├── uninstall_vhid.sh            # 一键完整卸载内核驱动与所有 UUID 残留
│   └── generate_icons.swift         # 矢量图标生成脚本
├── tests/
│   ├── test_hid_protocols.c         # 键码映射、Bridge 回路与随机化 Socket 测试
│   ├── sd_e2e_test.m                # 独立进程端到端测试引擎（--e2e-test）
│   └── run_e2e_suite.py             # 32 项内核虚拟 HID 自动化测试套件
└── docs/
    ├── KERNEL_VHID.md               # 内核虚拟 HID 架构详解
    ├── CONTROL_API.md               # 随机化本地控制 Socket 接口说明
    ├── PRODUCT_HUNT_LAUNCH.md       # Product Hunt / HN / 社媒发布素材包
    └── assets/                      # 中英双版两列爆炸架构图
```

---

## 常见问题（FAQ）

**Q：为什么要彻底移除模式一（用户态 `CGEvent` 字段改写）？**  
A：用户态改写只能在事件流后段修补字段，仍可能在上游监听器或细节时序上留下合成特征。强制纯内核 DriverKit 虚拟 HID 后，事件从 `IOHID` 内核层原生产生，彻底根除应用层特征。

**Q：在 Apple Silicon Mac 上需要关闭 SIP 吗？**  
A：**完全不需要。** SkyPro 使用苹果官方现代 DriverKit 框架与 Apple 公证开源驱动 Karabiner-DriverKit-VirtualHIDDevice v9.0.0，全程保持 SIP 开启。

**Q：SkyPro 会注入或修改目标应用进程吗？**  
A：**绝不。** 窗口镜像（SkyLight 底层窗口合成）与虚拟 HID 输入（内核 IOHID）均工作在系统边界，零 dylib 注入、零内存 Hook。

**Q：如何防止虚拟键鼠按死 / 粘连？**  
A：三重硬件安全保护：（1）任意真实物理鼠标点击或按下物理 `Esc` 立即复位所有虚拟键鼠状态；（2）防粘连看门狗会在鼠标按键空闲 1.5 秒、键盘按键空闲 3.0 秒后自动释放；（3）进程退出或收到 `SIGTERM`/`SIGINT` 时同步发送硬件复位报文。

**Q：装了内核驱动以后能干净卸掉吗？**  
A：**可以一键彻底卸载。** 直接在菜单里点「一键卸载内核虚拟 HID 驱动…」，或执行 `sudo ./scripts/uninstall_vhid.sh`，连同 DriverKit 扩展、LaunchDaemon 和系统日志全部清干净。

---

## 隐私、安全与已知限制

- **100% 本地运行**：不联网、不统计、不上传任何数据（仅一键安装脚本会在本地无安装包时从 GitHub 下载官方公证的 Karabiner `.pkg`）。
- **仅支持 Apple Silicon（`arm64`）**：依赖 macOS 私有 `SkyLight` 符号，未来 macOS 大版本更新可能需要同步适配。
- **性能开销**：窗口镜像按受保护窗口逐帧抓图，超大尺寸或极高刷新率窗口会产生相应 GPU / CPU 占用。

---

## License

[MIT](LICENSE)
