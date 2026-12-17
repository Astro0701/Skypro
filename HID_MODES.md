# SkyDriver 双模式 HID 转换说明

SkyDriver 是全局生效、面向 Apple Silicon 高刷屏幕（200Hz+）优化的防截屏镜像与输入硬件化工具，提供两种可随时切换的工作模式（主界面、状态栏菜单、`/tmp/skydriver.sock` 均可热切换）。物理键鼠移动零拦截、点击/滚轮/按键走单层 P-Core 实时线程（<100ns 热路径）零延迟放行。

---

## 模式一：事件层改写（零驱动，极速硬件伪装）
- **原理**：在 Apple Silicon P-Core Mach Real-Time 线程上挂载单层 `kCGAnnotatedSessionEventTap`，同时覆盖 `HID` / `Session` / `AnnotatedSession` / `PostToPid` 全部 4 条系统注入路径；自动学习本机真实硬件 `f87` 设备 ID，原地解除 `f101` 写锁并将合成事件洗白为 `f41=0 / f42=0 / f45=1 / f87=本机硬件ID / f7=3`。
- **特点**：无需安装任何驱动、无需关 SIP、微秒级延迟、全程全局生效。

---

## 模式二：内核虚拟 HID（Karabiner 驱动级虚拟键鼠，免关 SIP）
- **原理**：全局拦截并吞掉软件合成键鼠事件，通过独立无锁通道交由 root 桥接进程 `SkyDriverHIDBridge` 发送标准 USB HID 键盘/鼠标报文给苹果已公证的开源 DriverKit 驱动 **Karabiner-DriverKit-VirtualHIDDevice v9.0.0**，由 macOS 内核 IOHID 子系统重新生出真硬件 HID 事件。
- **安装方式**：在 SkyDriver 主界面「内核虚拟 HID」行点击「一键安装」，按系统提示授权即可；也可在「系统设置 → 通用 → 登录项与扩展 → 驱动程序扩展」中打开 Karabiner VirtualHIDDevice 开关。
- 完成后状态显示「已就绪」，点击「内核虚拟 HID」即可生效。

---

## 安全保护与边界处理
- 默认开启 **「驱动未就绪时自动降级模式一」**（位于右下角 `···` 菜单中），驱动未启动时自动安全降级，不会丢失操作。
- 针对纯 Unicode 文本注入（如中文、全角标点、Emoji 代理对），模式二会自动以模式一硬件字段放行，既不丢字也不触发进程注入特征。
- 针对 `CGEventPostToPid` 定向发给后台非前台窗口的事件，自动以模式一原地硬件化放行，避免误送到前台窗口。

---

## 本地控制接口 (`/tmp/skydriver.sock`)
```bash
# 查看状态
echo '{"cmd":"status"}' | nc -U /tmp/skydriver.sock

# 切换模式：off | mode1 | mode2a
echo '{"cmd":"mode","mode":"mode2a"}' | nc -U /tmp/skydriver.sock

# 端到端全路径 32 项自动化测试
/Applications/SkyDriver.app/Contents/MacOS/SkyDriver --e2e-test <targetPid>
```
