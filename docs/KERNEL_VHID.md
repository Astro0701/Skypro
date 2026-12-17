# SkyPro · Kernel Virtual HID Architecture

SkyPro enforces **pure Kernel Virtual HID** on Apple Silicon macOS—user-space event field rewriting has been completely removed so synthetic input never relies on fragile `CGEvent` spoofing.

---

## Why Kernel Virtual HID Only?

Target applications on macOS inspect delivered `CGEvent` metadata (`f41` source PID, `f87` IOHID device ID, `f42` userData, `f45` stateID) at the application layer. Rewriting fields in user-space event taps still leaves event-layer artifacts and timing mismatches.

SkyPro goes **one full architectural layer deeper**:

1. **Intercept & Drop Early**: A P-Core Mach real-time `CGEventTap` pipeline intercepts synthetic mouse/keyboard events before WindowServer commits them.
2. **UUID-Isolated Root Bridge (`SkyProHIDBridge`)**: Installed under UUID-randomized `/Library/Application Support/<uuid>/<uuid>` and `/Library/LaunchDaemons/com.local.<uuid>.plist`. On every daemon start, it binds a fresh hidden UUIDv4 Unix socket (`/tmp/.<uuidv4>.sock`) and deletes it on exit.
3. **Kernel IOHID Emission**: `SkyProHIDBridge` delivers the reports to the Apple-notarized open-source **Karabiner-DriverKit-VirtualHIDDevice v9.0.0** DriverKit system extension. macOS `IOHID` natively synthesizes genuine hardware events from the kernel layer upward.

---

## Mandatory 3-Prerequisite Gate

SkyPro refuses to unlock window mirroring or input protection until **all 3 prerequisites** are active:

1. **Screen Recording** — required for `SkyLight` behind-window pixel mirroring.
2. **Accessibility** — required for P-Core real-time `CGEventTap` interception.
3. **Kernel Virtual HID Driver** — Karabiner DriverKit v9.0.0 installed, activated, and reporting both `kbd_ready = 1` and `pointing_ready = 1`.

If any prerequisite is revoked or the driver is uninstalled, SkyPro immediately disables taps, clears all mirrors, and returns to the setup gate.

---

## One-Click Install & Complete Uninstall

### Install
Click **One-Click Install** inside SkyPro's onboarding gate, or run:
```bash
sudo ./scripts/install_vhid.sh
```
Then approve the extension in **System Settings → General → Login Items & Extensions → Driver Extensions**. **Disabling SIP is never required.**

### Complete Uninstall
Click **One-Click Uninstall Kernel Virtual HID Driver…** in the menu bar or `···` menu, or run:
```bash
sudo ./scripts/uninstall_vhid.sh
```
This cleanly deactivates the DriverKit system extension, reads the install-time UUID manifest, unloads and deletes all UUID LaunchDaemons, removes the UUID support & log directories and Karabiner DriverKit files, and forgets the installer receipt.

---

## Safety Mechanisms

- **Zero 200Hz+ Pointer Overhead**: Physical `kCGEventMouseMoved` events are not intercepted during normal operation.
- **Instant Human Takeover**: Any real physical mouse click or pressing physical `Esc` immediately resets virtual HID buttons and keys.
- **Anti-Stick Watchdog**: Automatically releases held virtual mouse buttons after 1.5s idle and held virtual keys/modifiers after 3.0s idle.
- **Unicode / IME & `NX_SYSDEFINED`**: Pure multi-byte Unicode strings (Chinese/Emoji) and `CGEventType 14` events that cannot be expressed as a single USB HID usage code pass through cleanly without breaking IME input.
