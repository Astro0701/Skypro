# SkyPro Local Control API (Randomized Per-Launch Socket)

To avoid leaving any static, fingerprintable socket paths in `/tmp`, **SkyPro generates a cryptographically random UUID Unix domain socket path on every launch** inside the current user's private macOS temporary directory (`$TMPDIR/<uuid>.sock`, mode `0600`) and deletes it on exit.

---

## Discovering the Active Socket

SkyPro records its live control socket path in user-scoped `NSUserDefaults` (`com.skypro.app`):

```bash
SOCK="$(defaults read com.skypro.app SDControlSocketPath)"
```

You can also click **Copy Active Control Socket Path** in the `···` menu, or override the path explicitly at launch via `SKYPRO_CONTROL_SOCK=/path/to/sock`.

All requests and responses are single-line JSON objects delimited by `\n`.

---

## Commands

| `cmd` | Parameters | Description |
|---|---|---|
| `status` | — | Return PID, active randomized socket path, `prerequisitesReady`, mirror status, active input mode (`off` \| `vhid`), tap state, Kernel VHID bridge/driver health, and event counters. |
| `mode` | `mode`: `"off"` \| `"vhid"` | Enable or disable Kernel Virtual HID input protection (refused if `prerequisitesReady != 1`). |
| `mirror` | `enabled`: `true` \| `false` *(optional)* | Enable or disable behind-window mirroring (refused if `prerequisitesReady != 1`). |
| `vhid_status` | — | Actively probe `SkyProHIDBridge` and return the updated `status` payload. |
| `inspect_windows` | — | List up to 30 visible standard/panel windows with `CGWindow` and `SkyLight` sharing states and protection status. |
| `screenshot` | `path` *(optional, defaults to random file in `$TMPDIR`)*, `wid`: uint32 *(optional)* | Capture full screen or a specific window ID via `screencapture -x`. |

---

## Examples

```bash
SOCK="$(defaults read com.skypro.app SDControlSocketPath)"

# Query status & Kernel VHID health
echo '{"cmd":"status"}' | nc -U "$SOCK"

# Toggle Kernel Virtual HID protection
echo '{"cmd":"mode","mode":"vhid"}' | nc -U "$SOCK"
echo '{"cmd":"mode","mode":"off"}'  | nc -U "$SOCK"

# Toggle behind-window mirroring
echo '{"cmd":"mirror","enabled":true}' | nc -U "$SOCK"

# Inspect on-screen windows & sharing states
echo '{"cmd":"inspect_windows"}' | nc -U "$SOCK"
```
