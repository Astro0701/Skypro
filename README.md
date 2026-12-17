# SkyDriver

**macOS 全局输入事件中间件与窗口镜像工具**（Apple Silicon / macOS 13+）。

SkyDriver 是一个独立运行的原生 macOS 应用，工作在应用层之下的系统边界上，提供两项互不干扰的能力：

1. **输入事件归一化**：在事件分发层（模式一）或内核虚拟 HID 层（模式二）把软件合成事件转换为与真实硬件一致的事件，并可通过本地接口注入键鼠操作。
2. **窗口镜像**：通过 SkyLight 抓取窗口真实像素，在目标窗口正下方维护一个同层镜像窗口，使 `sharingType = none` 的窗口内容重新可被系统截屏 / 录屏 API 读取。

SkyDriver 对系统内的所有窗口和应用一视同仁：不针对任何特定应用，不修改目标应用，不注入、不 hook 目标进程。

---

## 原理

![SkyDriver 原理拆解图](docs/assets/principle-exploded.png)

一张爆炸拆解图看懂 SkyDriver 在哪一层工作：

- **应用层**：应用只拿到最终交付的 `CGEvent`（`f41` 来源 PID、`f87` 设备 ID、`f42` userData、`f45` stateID）和窗口服务器返回的像素。
- **模式一（事件层改写）**：在 `AnnotatedSession` 层挂全局 `CGEventTap`，把软件合成事件原地归一化为硬件字段（`f41=0 / f42=0 / f45=1 / f87=本机硬件设备 ID / 鼠标 f7=3`）。
- **模式二（内核虚拟 HID）**：吞掉合成事件，经 Karabiner DriverKit 虚拟 HID 设备发出标准 HID 报文，由内核 IOHID 子系统重新生成真实硬件事件。
- **窗口镜像**：SkyLight 直接抓取目标窗口真实像素，在目标窗口正下方放置一个同层 `sharingType=readWrite` 的镜像窗口，让系统截屏 / 录屏 API 读到正常窗口内容。

应用层看到的字段和像素与真实硬件场景完全一致，所以不需要修改目标应用、不需要注入或 hook 目标进程。

### 屏幕获取与键鼠来源获取分别在哪一层

![为什么 SkyDriver 更底层](docs/assets/principle-layers.png)

- **屏幕获取**：一般软件通过 WindowServer / SkyLight 层的 `ScreenCaptureKit` / `CGWindowList` 读取窗口像素；SkyDriver 的窗口镜像在同一层直接抓取目标窗口真实像素，并在目标窗口正下方放置同层 `sharingType=readWrite` 镜像窗口。
- **键鼠来源获取**：一般软件在应用层拿到 `CGEvent` 后读取 `f41`（来源 PID）/ `f87`（设备 ID）判断来源；SkyDriver 模式一在更低的 `AnnotatedSession` 事件分发层原地归一化，模式二直达最底的 `IOHID` 内核层，由虚拟 HID 设备重新生成真实硬件事件。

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
# 先启动配套测试靶子 SkyDriver Test Demo（https://github.com/tu95/skydriver-test-demo）
python3 tests/run_e2e_suite.py
```

默认目标进程名为 `SkyDriverTestDemo`，事件日志为 `/tmp/skydriver_testdemo_events.log`，可通过环境变量覆盖：

```bash
SKYDRIVER_E2E_TARGET_APP=SkyDriverTestDemo \
SKYDRIVER_E2E_TARGET_LOG=/tmp/skydriver_testdemo_events.log \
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
docs/assets/             原理拆解图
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
