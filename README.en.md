<div align="center">

<img src="docs/assets/logo.png" width="92" height="92" alt="Skypro Logo" />

# Skypro

**Prevent target apps from detecting AI Computer Use clicks & input on macOS — 100% zero hooks.**<br/>
*Zero Hooks · Zero Process Injection · SIP Enabled · Pure Kernel Virtual HID · Apple Silicon (`arm64`)*

[![macOS](https://img.shields.io/badge/macOS-13%20Ventura%20%7C%2014%20Sonoma%20%7C%2015%20Sequoia%2B-000000?logo=apple&logoColor=white)](#supported-macos--requirements)
[![Arch](https://img.shields.io/badge/Arch-Apple%20Silicon%20(arm64)-2563EB)](#supported-macos--requirements)
[![Input](https://img.shields.io/badge/Input-Kernel%20DriverKit%20Virtual%20HID-0D9488)](#architecture)
[![License](https://img.shields.io/badge/License-MIT-4F46E5)](LICENSE)

[简体中文](README.md) | **English**

</div>

---

## Architecture

![Skypro Architecture — Behind-Window Mirroring & Kernel Virtual HID](docs/assets/architecture-exploded.webp)

- **Window Mirroring (Left)** — Scans `sharingType = none` windows on an E-Core thread, captures pixels via `SkyLight`, and renders a click-through `readOnly` mirror directly underneath (`NSWindowBelow`). Hides instantly during drags; throttles in the background.
- **Kernel Virtual HID (Right)** — Drops synthetic `CGEvent` input (including `MouseMoved`) in a 3-layer P-Core RT EventTap and re-emits genuine USB HID reports from `IOHID / DriverKit` (`Karabiner-DriverKit-VirtualHIDDevice v9.0.0`). Physical hardware events pass through in `<100 ns`.

---

## Key Features

- **Undetectable AI Computer Use (Zero Hooks)** — Prevents apps clicked by AI Computer Use from detecting synthetic automation, with **zero hooks, zero dylib injection, and zero target-app modification** (SIP stays enabled).
- **Pure Kernel Virtual HID** — Synthetic input is re-emitted natively inside macOS `IOHID / DriverKit` with zero user-space event spoofing.
- **Strict 3-Gate Lock** — Actively requests **Screen Recording**, **Accessibility**, and **Kernel Virtual HID** on launch; stays locked until all three pass.
- **Full UUID Path Isolation** — Every path outside `/Applications/Skypro.app` is UUID-randomized:
  - Control socket: `$TMPDIR/<uuid>.sock` (`0600`, UUID generated once on first launch)
  - Bridge socket: `/tmp/.<uuidv4>.sock` (`0600`, UUID generated once at install time)
  - App logs: `~/Library/Logs/<uuid>/<uuid>.log` (`0700` / `0600`)
  - System support, LaunchDaemons & daemon logs: randomized UUIDs at install time
- **Architecture**: **Swift (SwiftUI) + Objective-C/C Hybrid** — Native macOS SwiftUI frontend with System Settings docked drag-to-grant permission helper, paired with a zero-overhead `-O3` Objective-C/C real-time engine.
- **Offline Driver Bundled** — Ships with Apple-notarized `Karabiner-DriverKit-VirtualHIDDevice-9.0.0.pkg` pre-bundled inside `Skypro.app/Contents/Resources/` for zero-network one-click install & complete uninstall.
- **Built-In Test Panel** — Click **Test** in the Skypro popover to launch the embedded independent test window (single download, zero extra permissions): defaults to `sharingType = none` anti-screenshot and captures the exact clicking software name/PID + `f41 / f87 / f42 / f45` for instant before/after comparison.
- **Triple Anti-Stick Safety** — Physical click or `Esc` resets virtual HID immediately; idle watchdog auto-releases stuck buttons (1.5s) & keys (3.0s); clean reset on exit.

---

## Supported macOS & Requirements

| Item | Requirement |
|---|---|
| **macOS** | **macOS 13 Ventura, macOS 14 Sonoma, macOS 15 Sequoia+** |
| **Architecture** | **Apple Silicon (`arm64`)** — M1 / M2 / M3 / M4 |
| **SIP** | **Stays Enabled** (no SIP disable required) |
| **Permissions** | Screen Recording + Accessibility |
| **Kernel Driver** | [Karabiner-DriverKit-VirtualHIDDevice](https://github.com/pqrs-org/Karabiner-DriverKit-VirtualHIDDevice) v9.0.0 (built-in one-click install & uninstall) |

---

## Quick Start

1. Download **`Skypro-v0.0.3-macOS-arm64.zip`** from [Releases](https://github.com/tu95/Skypro/releases), unzip, and drag to `/Applications`.
2. Launch `Skypro.app`, grant **Screen Recording** & **Accessibility**, and click **One-Click Install** for the Kernel Virtual HID driver.
3. Approve the driver in **System Settings → General → Login Items & Extensions → Driver Extensions**, then click **Test** in the panel to verify anti-screenshot and kernel HID before/after yourself.

If Gatekeeper warns on an ad-hoc build:

```bash
xattr -cr /Applications/Skypro.app
```

### Complete Uninstall

Open the Skypro panel and choose **`⋯` → Uninstall Kernel Driver…**, or run:

```bash
sudo /Applications/Skypro.app/Contents/Resources/uninstall_vhid.sh
```

---

## Build & Test

```bash
./build.sh        # Build all-in-one Skypro.app (with built-in test panel) & SkyproHIDBridge
make test         # Keymap, Karabiner v9 loopback, randomized socket & classifier unit tests
make e2e          # 32-case live E2E suite (click "Test" in Skypro first)
```

---

## Roadmap

- [x] **SwiftUI + ObjC/C Hybrid Architecture** — Native SwiftUI frontend + zero-overhead C/Objective-C real-time engine.
- [x] **Offline Bundled Notarized Driver** — Pre-bundled `Karabiner-DriverKit-VirtualHIDDevice-9.0.0.pkg` for zero-network one-click install & uninstall.
- [ ] **First-Party DriverKit `.dext`** — Independent self-signed Skypro DriverKit virtual HID extension once Apple `com.apple.developer.driverkit.family.hid.virtual.device` entitlement is approved.

---

## Acknowledgments

Skypro's Kernel Virtual HID pipeline bundles and builds upon **[Karabiner-DriverKit-VirtualHIDDevice](https://github.com/pqrs-org/Karabiner-DriverKit-VirtualHIDDevice)** (`v9.0.0`), an Apple-notarized open-source macOS DriverKit virtual HID extension created by **Fumihiko Takayama ([pqrs-org](https://github.com/pqrs-org))** and generously released into the public domain. Deep gratitude to the Karabiner-Elements project for making SIP-safe kernel-level virtual HID possible on modern macOS.

---

## Docs & License

- [Kernel Virtual HID Guide](docs/KERNEL_VHID.md) · [Control Socket RPC](docs/CONTROL_API.md)
- 100% local execution, zero telemetry. Licensed under [MIT](LICENSE).
