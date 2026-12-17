# SkyPro — Product Hunt & Community Launch Kit

Ready-to-paste launch assets for **Product Hunt**, **Hacker News (Show HN)**, **Reddit**, and **X / Twitter**.

---

## 1. Product Hunt Submission Fields

### Product Name
`SkyPro`

### Tagline *(58 / 60 chars)*
`Kernel-level virtual HID & window mirroring for macOS`

*(Punchier alternative — 57 chars):*
`Native kernel HID & capture-window mirroring for Mac`

### Short Description *(248 / 260 chars)*
`SkyPro runs at the macOS OS boundary on Apple Silicon—no SIP disable, no dylib injection, no process hooks. It mirrors NSWindowSharingNone windows via SkyLight and emits genuine DriverKit kernel virtual HID input with per-launch randomized sockets.`

### Topics (pick up to 3)
- `Mac`
- `Developer Tools`
- `Open Source`

### Gallery Slides Order (Recommended)
1. **Hero Slide**: `docs/assets/architecture-exploded.webp` (Two-column exploded diagram showing Screen Capture Mirroring on the left and Kernel Virtual HID below the Input Detection Layer on the right).
2. **Slide 2**: Screenshot of SkyPro's clean macOS popover UI (3-gate onboarding → unlocked dark/light mode card).
3. **Slide 3**: Terminal demo showing `make test` + randomized control socket discovery (`defaults read com.skypro.app SDControlSocketPath`) + 32-case E2E green output.
4. **Slide 4**: One-click DriverKit install & complete one-click uninstall flow (zero SIP disable).

---

## 2. First Maker Comment (Copy-Paste right after launch)

> Hey Product Hunt! 👋
>
> I'm excited to launch **SkyPro** — an open-source, native Objective-C / C system-boundary utility for Apple Silicon Macs (`macOS 13+`).
>
> ### Why I built SkyPro
> If you've ever built macOS desktop automation, QA harnesses, accessibility tools, or AI computer-use agents, you've probably hit two brutal walls on modern macOS:
>
> 1. **Capture-protected windows (`NSWindowSharingNone`)** turn into black voids under `ScreenCaptureKit` and `screencapture`.
> 2. **Software-synthesized `CGEvent` input** gets flagged at the application layer (`f41` source PID, `f87` device ID, `f42` userData, `f45` stateID) — and user-space field rewriting still leaves subtle event-layer artifacts.
>
> Most workarounds tell you to disable SIP, inject dylibs, or hook target apps. I wanted something **clean, external, open-source, and reversible**.
>
> ### How SkyPro solves both at the OS boundary
> - **Behind-Window Mirroring**: Runs on an Apple Silicon E-Core thread, discovers `sharingType = none` windows globally, captures pixels via `SkyLight`, and composites a borderless click-through mirror directly below the protected window at the exact same window level — with instant hide during drags and adaptive throttling in the background.
> - **Pure Kernel Virtual HID (No Mode 1 Compromises)**: Consumes synthetic events early on a P-Core Mach real-time thread and relays standard USB HID reports through a root helper (`SkyProHIDBridge`) to the Apple-notarized open-source **Karabiner-DriverKit-VirtualHIDDevice v9.0.0**. Events are born natively inside macOS `IOHID` — **without disabling SIP**.
> - **Zero Static `/tmp` Footprints**: Both the user control socket and the root bridge socket randomize their paths on every launch and clean up automatically on exit.
> - **Complete One-Click Uninstall**: Built-in GUI & CLI uninstaller cleanly deactivates the DriverKit extension and removes every LaunchDaemon, binary, and log.
>
> It's 100% MIT-licensed and runs completely locally. Would love your technical feedback, questions, and ideas on the architecture! 🚀

---

## 3. Show HN (Hacker News) Post

**Title:** `Show HN: SkyPro – Kernel DriverKit Virtual HID & SkyLight Window Mirroring for macOS`

**Body:**
> Hi HN, I built **SkyPro**, a native Objective-C/C macOS (`arm64`, macOS 13+) utility that explores two OS-boundary pipelines without process injection, dylib hooking, or disabling SIP:
>
> 1. **Behind-Window Mirroring**: Discovers `NSWindowSharingNone` windows on an E-Core thread, captures live pixels via `SLSCaptureWindowsContentsToRectWithOptions`, and maintains a click-through `NSWindowSharingReadOnly` mirror ordered directly below each window (`NSWindowBelow` + `SLSOrderWindow`), hiding instantaneously on chrome drags to prevent visual bleed.
> 2. **Pure Kernel Virtual HID**: Instead of spoofing `CGEvent` integer fields in user space, SkyPro intercepts synthetic events on a P-Core Mach real-time `CGEventTap` (leaving `kCGEventMouseMoved` unsubscribed so 200Hz+ physical mice have zero overhead) and forwards USB HID reports over a per-launch randomized Unix socket to an Apple-notarized Karabiner DriverKit VirtualHIDDevice v9.0.0 daemon.
>
> Also includes a mandatory 3-prerequisite startup gate (Screen Recording + Accessibility + Kernel VHID), anti-stick watchdogs with instant physical-input takeover, randomized ephemeral IPC sockets, and a complete one-click GUI/CLI DriverKit uninstaller.
>
> Repo (MIT): `<your-github-repo-url>`

---

## 4. X / Twitter Launch Thread (English)

**Tweet 1 (Hook):**
> Your macOS app thinks `NSWindowSharingNone` + `CGEvent` source checks make it uncapturable and un-automatable.
>
> Meet **SkyPro** — open-source Apple Silicon middleware that operates cleanly *below* both at the OS kernel boundary.
>
> - Zero process injection
> - Zero dylib hooks
> - Zero SIP disable
> - Pure DriverKit Kernel Virtual HID
>
> 🧵👇 [attach `docs/assets/architecture-exploded.webp`]

**Tweet 2 (Architecture):**
> Most tools fight at the app layer and break on every update.
>
> SkyPro splits into two clean OS-boundary stacks:
> 1️⃣ SkyLight behind-window mirroring (E-Core, drag-aware, adaptive FPS)
> 2️⃣ Pure Kernel Virtual HID via Apple-notarized DriverKit (P-Core Mach RT, 0ms overhead on 200Hz+ mice)

**Tweet 3 (Security & Hygiene):**
> Clean engineering details baked in:
> • Mandatory 3-way gate (Screen Recording + Accessibility + Kernel HID)
> • Randomized ephemeral IPC sockets on every launch (zero static `/tmp` fingerprints)
> • Anti-stick watchdogs + instant physical mouse/Esc takeover
> • Complete one-click DriverKit uninstaller
>
> Open-source (MIT): `<your-github-repo-url>`

---

## 5. 中文社媒发布文案（即刻 / 小红书 / V2EX / 公众号）

**标题：**
> 开源了个 macOS 底层黑科技 **SkyPro（天空上的老司机）**：免关 SIP、零注入、零 Hook，直接在内核边界双杀防截屏与反合成输入！

**正文：**
> 做 macOS 自动化、GUI Agent 或无障碍辅助的同学，一定踩过这两个终极天坑：
> 1. 遇到 `sharingType = none`（防截屏）窗口，系统录屏 / 截屏直接全黑；
> 2. 普通 `CGEvent` 软件模拟键鼠，在应用层一查 `f41 / f87 / f42 / f45` 直接露馅。
>
> 今天把 **SkyPro** 彻底重构开源了（纯 Objective-C / C，MIT 协议，Apple Silicon 原生）：
> - **左路 · 底层窗口镜像**：E-Core 自动发现防截屏窗口，经 SkyLight 抓取像素在原窗口正下方同层渲染镜像窗，系统截屏 API 直接可读，拖拽防露边；
> - **右路 · 纯内核虚拟 HID**：彻底砍掉容易留特征的应用层改写，强制走 Apple 公证开源 DriverKit 驱动，从内核 `IOHID` 层原生产生真实硬件键鼠事件，**全程免关 SIP**；
> - **极致工程洁癖**：所有本地 Socket 每次启动全随机化、`/tmp` 零特征残留、200Hz+ 物理鼠标零拦截、内置一键安装 + 一键完整卸载内核驱动。
>
> 配了一张两列爆炸架构图，一眼看懂每层怎么工作的 👇
> GitHub：`<your-github-repo-url>`
