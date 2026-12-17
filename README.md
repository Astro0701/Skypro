# SkyDriver

**macOS 全局输入事件中间件与窗口镜像工具**（Apple Silicon / macOS 13+）。

SkyDriver 是一个独立运行的原生 macOS 应用，工作在应用层之下的系统边界上，提供两项互不干扰的能力：

1. **输入事件归一化**：在事件分发层（模式一）或内核虚拟 HID 层（模式二）把软件合成事件转换为与真实硬件一致的事件，并可通过本地接口注入键鼠操作。
2. **窗口镜像**：通过 SkyLight 抓取窗口真实像素，在目标窗口正下方维护一个同层镜像窗口，使 `sharingType = none` 的窗口内容重新可被系统截屏 / 录屏 API 读取。

SkyDriver 对系统内的所有窗口和应用一视同仁：不针对任何特定应用，不修改目标应用，不注入、不 hook 目标进程。

---

## 原理

### 1. 所处层级：为什么应用层分辨不出来

![SkyDriver 所处层级](docs/assets/01-layers.png)

- 应用层拿到的只是最终交付的 `CGEvent`（读取 `f41` 来源 PID、`f87` 设备 ID、`f42` userData、`f45` stateID 等字段）以及窗口服务器给出的窗口像素。
- SkyDriver 工作在更底层：
  - **模式一**：在 `AnnotatedSession` 层挂载全局 `CGEventTap`，把合成事件原地归一化为硬件字段；
  - **模式二**：通过 Karabiner DriverKit 虚拟 HID 设备发出标准 HID 报文，由内核 IOHID 子系统重新生成真实硬件事件；
  - **窗口镜像**：在 WindowServer / SkyLight 层抓取目标窗口像素并放置同层镜像窗口。

### 2. 事件字段对照

![事件字段对照](docs/assets/02-event-fields.png)

应用层常用 `f41`（来源进程 PID）和 `f87`（设备 ID）判断事件是否来自真实硬件。SkyDriver 模式一把合成事件原地改写为 `f41=0 / f42=0 / f45=1 / f87=本机硬件设备 ID / 鼠标 f7=3`；模式二则由内核虚拟 HID 设备直接产生真实硬件事件。两者到达应用层时字段完全一致。

### 3. 内部架构

![SkyDriver 内部架构](docs/assets/03-architecture.png)

- **事件 Tap 实时线程**：P-Core Mach Real-Time 线程，物理键鼠零拦截直接放行；合成事件走单层无锁热路径。
- **出口硬断言**：离开 SkyDriver 进入目标应用前的所有非空事件统一校验 `f41==0 && f87!=0 && f42==0 && f45==1`，不满足立即修正并记录 `EXIT_ASSERT`。
- **模式二转发队列**：独立无锁环形队列，经 root 守护进程 `SkyDriverHIDBridge` 转发至 Karabiner VirtualHIDDevice；带 1.5s 看门狗、人工接管复位与后端不可用自动降级。
- **窗口镜像线程**：SkyLight 抓取目标窗口像素，维护同层镜像窗口；仅在目标或 SkyDriver 位于前台时显示，拖拽时隐藏并在 80ms 后恢复。
- **本地控制接口**：`/tmp/skydriver.sock`（权限 0600），JSON 行协议，见 [INJECT.md](INJECT.md)。

### 4. 窗口镜像原理

![窗口镜像原理](docs/assets/04-mirror.png)

当目标窗口将 `sharingType` 设为 `none` 时，系统截屏 / 录屏 API 读不到它的像素。SkyDriver 通过 SkyLight 私有 API `SLSCaptureWindowsContentsToRectWithOptions` 直接抓取窗口真实像素，并在目标窗口正下方（相同 window level）放置一个 `sharingType = readWrite` 的镜像窗口，绘制相同内容。任何从窗口服务器读取可见窗口的截屏 / 录屏调用方都会读到这个普通可读窗口，画面与目标窗口完全重合。

---

## 两种输入模式

详见 [HID_MODES.md](HID_MODES.md)。

| | 模式一：事件层改写 | 模式二：内核虚拟 HID |
|---|---|---|
| 原理 | 全局 `CGEventTap` 原地归一化事件字段 | 吞掉合成事件，经 Karabiner DriverKit 虚拟 HID 设备重新发出 |
| 依赖 | 无需驱动 | 需安装 Karabiner-DriverKit-VirtualHIDDevice v9.0.0 |
| 延迟 | 微秒级（P-Core RT 线程） | 内核 HID 路径 |
| 适用 | 默认 / 零驱动场景 | 需要事件由内核 IOHID 层真实产生的场景 |

两种模式可在主界面、状态栏菜单或 `/tmp/skydriver.sock` 中热切换。

---

## 系统要求

- Apple Silicon Mac（arm64），macOS 13.0 及以上
- 辅助功能（Accessibility）权限：安装全局事件 Tap
- 屏幕录制（Screen Recording）权限：通过 SkyLight 抓取窗口像素
- 模式二额外需要安装 [Karabiner-DriverKit-VirtualHIDDevice](https://github.com/pqrs-org/Karabiner-DriverKit-VirtualHIDDevice) v9.0.0（应用内提供一键安装脚本，无需关闭 SIP）

---

## 构建

```bash
./build.sh
```

构建产物：

- `SkyDriver.app`（主应用，包含 `SkyDriverHIDBridge` 与安装脚本等资源）
- `SkyDriverHIDBridge`（模式二 root 桥接守护进程）

默认使用 ad-hoc 签名。如需使用本机开发者证书，可设置环境变量：

```bash
CODESIGN_ID="<your codesign identity>" ./build.sh
```

## 使用

1. 启动 `SkyDriver.app`，按引导授予辅助功能与屏幕录制权限。
2. 在主界面或状态栏菜单选择输入模式（关闭 / 模式一 / 模式二）。
3. 通过状态栏菜单或 `/tmp/skydriver.sock` 控制镜像与输入注入，详见 [INJECT.md](INJECT.md)。

## 测试

内置 32 项端到端自动化测试，覆盖 4 条 CGEvent 注入路径（HID / Session / AnnotatedSession / PostToPid）、4 种 EventSourceStateID、f42 标记锁定与透传、鼠标 / 滚轮 / 键盘 / 修饰键 / Unicode / Emoji 以及 `CGEventType 14`（NX_SYSDEFINED）事件，模式一与模式二各跑一轮：

```bash
python3 tests/run_e2e_suite.py
```

测试需要预先运行一个测试靶子应用（默认进程名 `TestTarget`，事件日志默认 `/tmp/skydriver_e2e_target.log`），可通过环境变量覆盖：

```bash
SKYDRIVER_E2E_TARGET_APP=TestTarget \
SKYDRIVER_E2E_TARGET_LOG=/tmp/skydriver_e2e_target.log \
python3 tests/run_e2e_suite.py
```

## 目录结构

```
SkyDriver.m              主应用源码（UI、事件 Tap、模式二转发、窗口镜像、socket API）
SkyDriverHIDBridge.c     模式二 root 桥接守护进程
sd_e2e_test.m            端到端测试入口（--e2e-test）
sd_vhid_proto.h          SkyDriver ↔ HIDBridge 协议定义
sd_hid_keymap.h          键码映射
sd_ch9329.c / .h         CH9329 串口 HID 后端
test_hid_protocols.c     HID 协议单元测试
tests/run_e2e_suite.py   双模式端到端测试套件
docs/assets/             原理图
build.sh                 构建脚本
install_mode2a_vhid.sh   模式二一键安装脚本
generate_icons.swift     图标生成脚本
INJECT.md                本地控制接口说明
HID_MODES.md             两种输入模式说明
```

## 隐私与安全

- 所有组件均为本地进程，不联网、不上传任何数据。
- 不修改目标应用、不注入、不 hook 目标进程。
- 仅读取窗口服务器允许公开访问的窗口元数据与像素。
- 模式二的 root 桥接守护进程只在本机 `/tmp/skydriver_vhid.sock` 暴露控制通道。

## 已知限制

- 仅支持 Apple Silicon，且依赖 macOS 的私有 SkyLight API 与 CGEvent 整数字段。
- 模式二依赖第三方开源的 Karabiner-DriverKit-VirtualHIDDevice，需用户授权安装其系统扩展。
- 窗口镜像针对单个窗口按像素抓取，超大面积或极高刷新率窗口会占用相应 CPU / GPU 资源。

## License

[MIT](LICENSE)
