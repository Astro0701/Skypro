<div align="center">

# SkyPro

### Your macOS App Thinks It's Uncapturable & Un-Automatable.<br/>SkyPro Operates Below Both—At the OS Kernel Boundary.

**Pure Kernel DriverKit Virtual HID · Behind-Window SkyLight Mirroring · Randomized Ephemeral IPC**<br/>
*Zero Process Injection · Zero Dylib Hooks · Zero SIP Disable · Native Apple Silicon (`arm64`)*

[![Platform](https://img.shields.io/badge/macOS-13%2B%20Apple%20Silicon-000000?logo=apple&logoColor=white)](#requirements)
[![Input](https://img.shields.io/badge/Input-Kernel%20DriverKit%20Virtual%20HID-0D9488)](#architecture)
[![SIP](https://img.shields.io/badge/SIP-No%20Disable%20Required-2563EB)](#requirements)
[![IPC](https://img.shields.io/badge/IPC-Per--Launch%20Randomized%20Sockets-EA580C)](#ephemeral-randomized-ipc--zero-tmp-footprint)
[![License](https://img.shields.io/badge/License-MIT-4F46E5)](LICENSE)

**English** | [简体中文](README.zh-CN.md)

</div>

---

> **TL;DR for Developers & AI Agents:** **SkyPro** is a native, open-source macOS (`arm64`) system-boundary utility built in Objective-C and C. It solves two of the hardest macOS automation and accessibility problems **without ever injecting code into target processes or disabling System Integrity Protection (SIP)**:
> 1. **Makes `NSWindowSharingNone` (`sharingType = none`) capture-protected windows readable** by `ScreenCaptureKit` / `screencapture` via a hardware-composited behind-window `SkyLight` mirror.
> 2. **Replaces synthetic `CGEvent` input with genuine Kernel `IOHID` hardware events** via an Apple-notarized **DriverKit Virtual HID** device—leaving user-space `CGEvent` spoofing behind completely.

---

## Architecture: Why Operating Lower Changes Everything

![SkyPro Architecture — Behind-Window Mirroring & Kernel Virtual HID](docs/assets/architecture-exploded.webp)

Most macOS tools try to fight applications *at the application layer*—injecting dylibs, swizzling selectors, or spoofing `CGEvent` integer fields in user space. Every one of those hacks is brittle, invasive, and trivially detectable.

**SkyPro operates cleanly beneath both walls across two completely independent system pipelines:**

### 1. Behind-Window Mirroring (Left Stack — Screen Capture Pipeline)
- **Where capture blocking happens**: Apps set `NSWindowSharingNone` (`sharingType = none`), causing `ScreenCaptureKit` and `screencapture` to black out or omit the window.
- **Where SkyPro operates**: On an Apple Silicon E-Core (`QOS_CLASS_UTILITY`) thread, SkyPro auto-discovers capture-protected windows globally (`0 <= layer < 20`), captures their live pixels directly via `SkyLight` (`SLSCaptureWindowsContentsToRectWithOptions`), and renders them onto a borderless, click-through `NSWindow` (`sharingType = readOnly`) ordered directly below (`NSWindowBelow` / `SLSOrderWindow`) the protected window at the exact same window level.
- **Zero jitter, adaptive power**: Mirrors instantaneously hide during titlebar/edge window drags so they never bleed out, and dynamically throttle frame rate when protected windows move to the background.

### 2. Pure Kernel Virtual HID Input (Right Stack — Hardware Event Pipeline)
- **Where input detection happens**: Target apps sit at the **Application Layer** and inspect delivered `CGEvent` metadata (`f41` source PID, `f87` hardware device ID, `f42` userData, `f45` stateID) to flag synthetic software automation.
- **Where SkyPro operates**: Instead of patching fields in user space, **SkyPro drops synthetic events early and re-emits genuine USB HID reports from the kernel `IOHID / DriverKit` layer** via our root bridge (`SkyProHIDBridge`) and the Apple-notarized open-source **Karabiner-DriverKit-VirtualHIDDevice v9.0.0**. Because events originate natively from macOS `IOHID` right above physical hardware, they flow untouched through `WindowServer` and `CGEvent` dispatch into target apps.
- **200Hz+ zero pointer lag**: SkyPro never subscribes to `kCGEventMouseMoved` during normal operation—physical high-refresh mice incur **0.000 ms** Mach RPC overhead.

---

## SkyPro vs. Traditional Approaches

| Capability | Dylib Injection / Hooking | User-Space `CGEvent` Spoofing | **SkyPro (System-Boundary Kernel HID)** |
|---|---|---|---|
| **Modifies target app / memory?** | Yes (fragile, breaks codesign) | No | **No (100% external & non-invasive)** |
| **Requires disabling SIP?** | Often Yes | No | **No (Apple-notarized DriverKit)** |
| **Input originates from kernel `IOHID`?** | No | No (leaves event-layer traces) | **Yes (real virtual USB HID device)** |
| **Captures `sharingType = none` windows?** | Requires per-app hooks | No | **Yes (global behind-window mirror)** |
| **200Hz+ physical mouse overhead** | Varies | Tap overhead if unoptimized | **Zero (`MouseMoved` unsubscribed)** |
| **Static `/tmp` socket fingerprints?** | Often Yes | Often Yes | **Zero (per-launch randomized IPC)** |
| **Clean one-click uninstall?** | Manual cleanup | N/A | **Built-in one-click GUI & CLI uninstaller** |

---

## Strict 3-Prerequisite Gate (No Silent Degrades)

SkyPro refuses to run in a weakened or half-configured state. On launch, it immediately requests permissions and enforces **all 3 prerequisites** before unlocking protection:

1. **Screen Recording** — for `SkyLight` behind-window mirroring.
2. **Accessibility** — for P-Core Mach real-time `CGEventTap` interception.
3. **Kernel Virtual HID Driver** — Karabiner DriverKit v9.0.0 installed, approved in System Settings, and reporting both virtual keyboard & pointing devices ready.

If any prerequisite is missing or revoked later, SkyPro immediately clears all mirrors, disables taps, and locks back to the setup screen—**never silently falling back to user-space field rewriting**.

---

## Zero Static Footprints: Full UUID Path Isolation

Aside from `/Applications/SkyPro.app` itself, **every single runtime and installed path is UUID-randomized** (like macOS native container UUIDs) so third-party scanners cannot scrape fixed paths or steal logs:

- **Control Socket (Per-Launch UUID)**: Generated freshly on every launch inside your private user `$TMPDIR` (`<uuid>.sock`, mode `0600`), automatically deleted on exit. Discoverable locally via:
  ```bash
  SOCK="$(defaults read com.skypro.app SDControlSocketPath)"
  echo '{"cmd":"status"}' | nc -U "$SOCK"
  ```
- **App Logs (Install-Time UUID)**: Stored at `~/Library/Logs/<uuid>/<uuid>.log` (dir `0700`, file `0600`).
- **System Support, Bridge Binary, LaunchDaemons & Logs (Install-Time UUIDs)**: `scripts/install_vhid.sh` generates fresh UUIDs at install time for `/Library/Application Support/<uuid>/<uuid>`, `/Library/Logs/<uuid>/<uuid>.log` (`0700`), and `/Library/LaunchDaemons/com.local.<uuid>.plist`.
- **Kernel Bridge Socket (Per-Start UUID)**: `SkyProHIDBridge` binds `/tmp/.<uuidv4>.sock` on every daemon start and deletes it cleanly on exit. Zero `/tmp/skypro*` files anywhere.

See [docs/CONTROL_API.md](docs/CONTROL_API.md) for all JSON-line RPC commands.

---

## Requirements

- **Mac**: Apple Silicon (`arm64`), **macOS 13.0 Ventura or later**
- **Permissions**: **Screen Recording** + **Accessibility** (prompted automatically on first launch)
- **Kernel Driver**: [Karabiner-DriverKit-VirtualHIDDevice](https://github.com/pqrs-org/Karabiner-DriverKit-VirtualHIDDevice) v9.0.0 — **one-click install & one-click uninstall built directly into SkyPro** (no SIP disable required)

---

## Build, Install & Complete Uninstall

### Build from Source

```bash
./build.sh
# or
make
```

Produces `SkyPro.app` (bundling `SkyProHIDBridge`, one-click installer/uninstaller scripts, LaunchDaemon plists, and docs) and standalone `SkyProHIDBridge`. Ad-hoc signed (`-`) by default; sign with your Apple Developer certificate via:

```bash
CODESIGN_ID="Developer ID Application: Your Name (TEAMID)" ./build.sh
```

### Quick Start

1. Launch `SkyPro.app` — it will automatically prompt for **Screen Recording** and **Accessibility**.
2. Click **One-Click Install** inside the setup gate (or run `sudo ./scripts/install_vhid.sh`).
3. Approve **Karabiner-DriverKit-VirtualHIDDevice** in **System Settings → General → Login Items & Extensions → Driver Extensions**.
4. Once all 3 green checkmarks appear, SkyPro automatically unlocks!

### Complete One-Click Uninstall

Want to completely remove the kernel driver and background daemons with zero leftovers? Click **Uninstall Kernel Virtual HID Driver…** in the menu bar or `···` menu—or run:

```bash
sudo ./scripts/uninstall_vhid.sh
```

This deactivates the DriverKit system extension cleanly, unloads and removes all LaunchDaemons, deletes `/Library/Application Support/SkyPro`, `/Library/Logs/SkyPro`, and Karabiner DriverKit files, and forgets the package receipt.

---

## Testing

### Unit, Bridge Loopback & Randomized Socket Tests
Verifies macOS `CGKeyCode` → USB HID Usage Page `0x07` mapping, live `SkyProHIDBridge` ↔ Mock Karabiner v9 protocol framing (pointing, keyboard, reset, invalid magic, half-close handling), and per-launch randomized bridge socket generation & teardown:

```bash
make test
```

### 32-Case End-to-End Kernel HID Suite
Tests all 4 `CGEvent` injection paths (`HID`, `Session`, `AnnotatedSession`, `PostToPid`), all 4 `CGEventSourceStateID` modes, clicks/double-click/right/middle/drag/scroll, modifiers, shortcuts, Unicode/Chinese/Emoji, `NX_SYSDEFINED`, anti-stick watchdogs, and Session `f42` tunneling:

```bash
# Start companion test target (https://github.com/tu95/skydriver-test-demo) first
make e2e
```

---

## Project Structure

```text
.
├── build.sh                         # One-command build, bundle & codesign script
├── Makefile                         # Targets: build / test / e2e / clean
├── src/
│   ├── common/
│   │   ├── sd_vhid_proto.h          # Karabiner v9 & SkyProHIDBridge binary wire ABI
│   │   └── sd_hid_keymap.h          # macOS CGKeyCode -> USB HID Usage Page 0x07
│   ├── app/
│   │   ├── main.m                   # Entry point, signal handlers & --e2e-test dispatch
│   │   ├── sd_state.[hm]            # Atomic state, ~/Library/Logs logger, prefs & RT policy
│   │   ├── sd_skylight.[hm]         # Thread-safe SkyLight private API wrapper
│   │   ├── sd_mirror.[hm]           # Behind-window mirror manager & E-Core capture loop
│   │   ├── sd_vhid_client.[hm]      # Dynamic randomized-endpoint bridge client & IOKit lookup
│   │   ├── sd_hid_relay.[hm]        # Async HID relay worker, drag convergence & watchdog
│   │   ├── sd_event_tap.[hm]        # P-Core Mach RT CGEventTap (Kernel Virtual HID only)
│   │   ├── sd_control_socket.[hm]   # Per-launch randomized JSON-line control socket
│   │   ├── sd_ui_views.[hm]         # Native macOS adaptive light/dark UI components
│   │   └── sd_app_delegate.[hm]     # 3-gate onboarding, controls, one-click install/uninstall
│   └── bridge/
│       └── SkyProHIDBridge.c        # Root LaunchDaemon with per-launch randomized socket
├── resources/
│   ├── Info.plist                   # com.skypro.app bundle metadata
│   └── AppIcon.icns                 # Pilot-plane vector icon
├── scripts/
│   ├── install_vhid.sh              # One-click UUID-isolated Karabiner DriverKit + bridge installer
│   ├── uninstall_vhid.sh            # Complete one-click DriverKit + UUID daemon uninstaller
│   └── generate_icons.swift         # Vector icon generator
├── tests/
│   ├── test_hid_protocols.c         # Keymap, bridge loopback & randomized socket tests
│   ├── sd_e2e_test.m                # External-process E2E harness (--e2e-test)
│   └── run_e2e_suite.py             # Automated 32-case Kernel VHID E2E runner
└── docs/
    ├── KERNEL_VHID.md               # Kernel Virtual HID deep dive
    ├── CONTROL_API.md               # Randomized control socket JSON RPC reference
    ├── PRODUCT_HUNT_LAUNCH.md       # Launch copy & media kit
    └── assets/                      # Bilingual two-column exploded diagrams
```

---

## Frequently Asked Questions (FAQ)

**Q: Why did SkyPro remove user-space `CGEvent` rewriting (Mode 1)?**  
A: User-space field rewriting only alters fields late in the `CGEvent` pipeline, leaving upstream metadata and timing anomalies detectable. By mandating **Kernel DriverKit Virtual HID**, every click, scroll, and keystroke is generated natively by macOS `IOHID`.

**Q: Do I have to disable SIP (System Integrity Protection) on Apple Silicon?**  
A: **No.** SkyPro uses Apple's modern **DriverKit** user-space kernel-extension framework via the Apple-notarized open-source Karabiner-DriverKit-VirtualHIDDevice v9.0.0. SIP stays 100% enabled.

**Q: Does SkyPro modify, patch, or hook any target application?**  
A: **Never.** Both window mirroring (SkyLight behind-window compositor layer) and input routing (Kernel Virtual HID) run strictly at OS boundaries with zero process injection.

**Q: How does SkyPro prevent stuck mouse buttons or keys?**  
A: Three layers of protection: (1) any real physical click or physical `Esc` press immediately resets virtual HID state; (2) an idle watchdog auto-releases stuck mouse buttons after 1.5s and stuck keys after 3.0s; (3) `SIGTERM`/`SIGINT` handlers synchronously issue a hardware reset before exiting.

**Q: Can I completely remove the kernel driver later?**  
A: **Yes.** Use the built-in **One-Click Uninstall** menu option or run `sudo ./scripts/uninstall_vhid.sh` to deactivate the DriverKit extension and wipe all LaunchDaemons, binaries, and logs cleanly.

---

## Privacy, Security & Limitations

- **100% local execution** — Zero telemetry, analytics, or outbound servers (the optional installer downloads the official notarized Karabiner `.pkg` from GitHub only if not already cached locally).
- **Apple Silicon only (`arm64`)** — Relies on macOS `SkyLight` window-server symbols; major future macOS releases may require symbol updates.
- **GPU/CPU scaling** — Behind-window mirroring captures protected windows per-window; very large high-refresh protected windows scale GPU compositing work proportionally.

---

## License

[MIT](LICENSE)
