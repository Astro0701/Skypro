#!/bin/bash
# install_vhid.sh — One-click installer for Skypro Kernel Virtual HID (Karabiner DriverKit v9.0.0)
# Every installed system path (support dir, bridge binary, logs, LaunchDaemon labels & plists)
# is UUID-randomized at install time so zero static paths exist outside /Applications/Skypro.app.
# Usage: sudo ./scripts/install_vhid.sh [--skip-activate] [local .pkg path]
set -euo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
SKIP_ACTIVATE=0
PKG_ARG=""

for arg in "$@"; do
  if [[ "$arg" == "--skip-activate" ]]; then
    SKIP_ACTIVATE=1
  elif [[ -z "$PKG_ARG" ]]; then
    PKG_ARG="$arg"
  fi
done

PKG_VER="9.0.0"
PKG_NAME="Karabiner-DriverKit-VirtualHIDDevice-${PKG_VER}.pkg"
PKG_URL="https://github.com/pqrs-org/Karabiner-DriverKit-VirtualHIDDevice/raw/main/dist/${PKG_NAME}"
KARABINER_DAEMON="/Library/Application Support/org.pqrs/Karabiner-DriverKit-VirtualHIDDevice/Applications/Karabiner-VirtualHIDDevice-Daemon.app/Contents/MacOS/Karabiner-VirtualHIDDevice-Daemon"
KARABINER_MGR="/Applications/.Karabiner-VirtualHIDDevice-Manager.app/Contents/MacOS/Karabiner-VirtualHIDDevice-Manager"
MANIFEST_PLIST="/Library/Preferences/com.skypro.app.plist"
TMP_DL_DIR=""

cleanup_tmp() {
  if [[ -n "${TMP_DL_DIR:-}" && -d "${TMP_DL_DIR:-}" ]]; then
    rm -rf "$TMP_DL_DIR"
  fi
}
trap cleanup_tmp EXIT

if [[ "$(id -u)" -ne 0 ]]; then
  echo "Please run with sudo: sudo $0"
  exit 1
fi

new_uuid() {
  uuidgen | tr '[:upper:]' '[:lower:]'
}

read_pref() {
  if [[ -f "$MANIFEST_PLIST" ]]; then
    /usr/libexec/PlistBuddy -c "Print :$1" "$MANIFEST_PLIST" 2>/dev/null || true
  fi
}

# Clean up any previous UUID-based or legacy fixed-path installation before installing fresh UUIDs
cleanup_previous() {
  local old_bplist old_kplist old_support old_log old_ep old_sock
  old_bplist="$(read_pref SDInstallBridgePlist)"
  old_kplist="$(read_pref SDInstallKarabinerPlist)"
  old_support="$(read_pref SDInstallSupportDir)"
  old_log="$(read_pref SDInstallLogDir)"
  old_ep="$(read_pref SDInstallEndpointFile)"

  for pl in \
    "$old_bplist" \
    "$old_kplist" \
    "/Library/LaunchDaemons/com.skypro.hidbridge.plist" \
    "/Library/LaunchDaemons/com.skypro.karabiner-vhid-daemon.plist" \
    "/Library/LaunchDaemons/com.skydriver.hidbridge.plist" \
    "/Library/LaunchDaemons/com.skydriver.karabiner-vhid-daemon.plist"; do
    if [[ -n "$pl" && -f "$pl" ]]; then
      launchctl bootout system "$pl" 2>/dev/null || true
      rm -f "$pl"
    fi
  done

  if [[ -n "$old_ep" && -f "$old_ep" ]]; then
    old_sock="$(tr -d '\r\n' < "$old_ep" 2>/dev/null || true)"
    if [[ "$old_sock" == /tmp/.*.sock ]]; then
      rm -f "$old_sock"
    fi
  fi
  if [[ -n "$old_support" && "$old_support" == "/Library/Application Support/"* && "$old_support" != "/Library/Application Support/" ]]; then
    pkill -f "$old_support" 2>/dev/null || true
    rm -rf "$old_support"
  fi
  pkill -x SkyproHIDBridge 2>/dev/null || true
  pkill -x SkyProHIDBridge 2>/dev/null || true
  pkill -x SkyDriverHIDBridge 2>/dev/null || true
  pkill -x Karabiner-VirtualHIDDevice-Daemon 2>/dev/null || true
  if [[ -n "$old_log" && "$old_log" == "/Library/Logs/"* && "$old_log" != "/Library/Logs/" ]]; then
    rm -rf "$old_log"
  fi
  rm -f "$MANIFEST_PLIST" /tmp/skydriver_vhid.sock
  rm -rf "/Library/Application Support/SkyPro" "/Library/Logs/SkyPro" \
         "/Library/Application Support/SkyDriver" "/Library/Logs/SkyDriver"
}

cleanup_previous

# Generate fresh per-installation UUIDs for every path outside /Applications/Skypro.app
SUPPORT_UUID="$(new_uuid)"
BIN_UUID="$(new_uuid)"
EP_UUID="$(new_uuid)"
SOCK_UUID="$(new_uuid)"
LOG_DIR_UUID="$(new_uuid)"
BRIDGE_LOG_UUID="$(new_uuid)"
BRIDGE_OUT_UUID="$(new_uuid)"
BRIDGE_ERR_UUID="$(new_uuid)"
KARABINER_OUT_UUID="$(new_uuid)"
KARABINER_ERR_UUID="$(new_uuid)"
BRIDGE_LABEL="com.local.$(new_uuid)"
KARABINER_LABEL="com.local.$(new_uuid)"

SUPPORT_DIR="/Library/Application Support/${SUPPORT_UUID}"
BRIDGE_DST="${SUPPORT_DIR}/${BIN_UUID}"
EP_FILE="${SUPPORT_DIR}/.${EP_UUID}"
BRIDGE_SOCK="/tmp/.${SOCK_UUID}.sock"
LOG_DIR="/Library/Logs/${LOG_DIR_UUID}"
BRIDGE_LOG="${LOG_DIR}/${BRIDGE_LOG_UUID}.log"
BRIDGE_OUT="${LOG_DIR}/${BRIDGE_OUT_UUID}.log"
BRIDGE_ERR="${LOG_DIR}/${BRIDGE_ERR_UUID}.log"
KARABINER_OUT="${LOG_DIR}/${KARABINER_OUT_UUID}.log"
KARABINER_ERR="${LOG_DIR}/${KARABINER_ERR_UUID}.log"
KPLIST="/Library/LaunchDaemons/${KARABINER_LABEL}.plist"
BPLIST="/Library/LaunchDaemons/${BRIDGE_LABEL}.plist"

mkdir -p "$SUPPORT_DIR" "$LOG_DIR"
chown root:wheel "$SUPPORT_DIR" "$LOG_DIR"
chmod 755 "$SUPPORT_DIR"
chmod 700 "$LOG_DIR"

echo "=== [1/4] Checking/installing Karabiner-DriverKit-VirtualHIDDevice v${PKG_VER} ==="
if [[ ! -x "$KARABINER_DAEMON" || ! -x "$KARABINER_MGR" ]]; then
  PKG_LOCAL=""
  if [[ -n "$PKG_ARG" && -f "$PKG_ARG" ]]; then
    PKG_LOCAL="$PKG_ARG"
  elif [[ -f "$DIR/$PKG_NAME" ]]; then
    PKG_LOCAL="$DIR/$PKG_NAME"
  elif [[ -f "$DIR/../Resources/$PKG_NAME" ]]; then
    PKG_LOCAL="$DIR/../Resources/$PKG_NAME"
  elif [[ -f "$DIR/../$PKG_NAME" ]]; then
    PKG_LOCAL="$DIR/../$PKG_NAME"
  else
    TMP_DL_DIR="$(mktemp -d)"
    PKG_LOCAL="${TMP_DL_DIR}/${PKG_NAME}"
    echo "Downloading notarized package: ${PKG_URL}"
    curl -fL --retry 2 "$PKG_URL" -o "$PKG_LOCAL"
  fi
  echo "Installing ${PKG_LOCAL}..."
  installer -pkg "$PKG_LOCAL" -target /
else
  echo "Karabiner VirtualHIDDevice already installed; skipping .pkg."
fi

echo "=== [2/4] DriverKit system extension activation ==="
if [[ "$SKIP_ACTIVATE" -eq 0 ]]; then
  echo "Requesting DriverKit system extension activation..."
  CONSOLE_USER="$(stat -f%Su /dev/console 2>/dev/null || true)"
  if [[ -n "$CONSOLE_USER" && "$CONSOLE_USER" != "root" && "$CONSOLE_USER" != "loginwindow" ]]; then
    CONSOLE_UID="$(id -u "$CONSOLE_USER" 2>/dev/null || true)"
    if [[ -n "$CONSOLE_UID" ]]; then
      launchctl asuser "$CONSOLE_UID" "$KARABINER_MGR" activate 2>/dev/null || "$KARABINER_MGR" activate || true
    else
      "$KARABINER_MGR" activate || true
    fi
  else
    "$KARABINER_MGR" activate || true
  fi
else
  echo "--skip-activate specified; activation will be triggered from Skypro GUI session."
fi

echo "=== [3/4] Installing UUID-randomized Karabiner Daemon LaunchDaemon ==="
cat > "$KPLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>${KARABINER_LABEL}</string>
    <key>ProgramArguments</key>
    <array>
        <string>${KARABINER_DAEMON}</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <true/>
    <key>StandardOutPath</key>
    <string>${KARABINER_OUT}</string>
    <key>StandardErrorPath</key>
    <string>${KARABINER_ERR}</string>
</dict>
</plist>
EOF
chown root:wheel "$KPLIST"
chmod 644 "$KPLIST"
launchctl bootout system "$KPLIST" 2>/dev/null || true
launchctl bootstrap system "$KPLIST"
launchctl kickstart -k "system/${KARABINER_LABEL}" || true

echo "=== [4/4] Installing UUID-randomized HID Bridge LaunchDaemon ==="
BRIDGE_SRC=""
for cand in \
  "$DIR/../MacOS/SkyproHIDBridge" \
  "$DIR/SkyproHIDBridge" \
  "$DIR/../SkyproHIDBridge" \
  "$DIR/../Skypro.app/Contents/MacOS/SkyproHIDBridge" \
  "$DIR/../MacOS/SkyProHIDBridge" \
  "$DIR/../SkyPro.app/Contents/MacOS/SkyProHIDBridge"; do
  if [[ -x "$cand" ]]; then
    BRIDGE_SRC="$cand"
    break
  fi
done
if [[ -z "$BRIDGE_SRC" ]]; then
  echo "SkyproHIDBridge executable not found; run ./build.sh first."
  exit 1
fi
cp "$BRIDGE_SRC" "$BRIDGE_DST"
chown root:wheel "$BRIDGE_DST"
chmod 755 "$BRIDGE_DST"

cat > "$BPLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>${BRIDGE_LABEL}</string>
    <key>ProgramArguments</key>
    <array>
        <string>${BRIDGE_DST}</string>
        <string>--bridge-sock</string>
        <string>${BRIDGE_SOCK}</string>
        <string>--endpoint-file</string>
        <string>${EP_FILE}</string>
        <string>--log</string>
        <string>${BRIDGE_LOG}</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <true/>
    <key>StandardOutPath</key>
    <string>${BRIDGE_OUT}</string>
    <key>StandardErrorPath</key>
    <string>${BRIDGE_ERR}</string>
</dict>
</plist>
EOF
chown root:wheel "$BPLIST"
chmod 644 "$BPLIST"

# Write UUID manifest XML plist directly (immune to cfprefsd caching across install/uninstall)
cat > "$MANIFEST_PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>SDInstallSupportDir</key>
    <string>${SUPPORT_DIR}</string>
    <key>SDInstallLogDir</key>
    <string>${LOG_DIR}</string>
    <key>SDInstallEndpointFile</key>
    <string>${EP_FILE}</string>
    <key>SDInstallBridgeLabel</key>
    <string>${BRIDGE_LABEL}</string>
    <key>SDInstallBridgePlist</key>
    <string>${BPLIST}</string>
    <key>SDInstallKarabinerLabel</key>
    <string>${KARABINER_LABEL}</string>
    <key>SDInstallKarabinerPlist</key>
    <string>${KPLIST}</string>
</dict>
</plist>
EOF
chown root:wheel "$MANIFEST_PLIST"
chmod 644 "$MANIFEST_PLIST"

launchctl bootout system "$BPLIST" 2>/dev/null || true
launchctl bootstrap system "$BPLIST"
launchctl kickstart -k "system/${BRIDGE_LABEL}" || true

sleep 1
echo "=== UUID-isolated installation complete ==="
if [[ -f "$EP_FILE" ]]; then
  echo "Active randomized bridge socket: $(cat "$EP_FILE")"
fi
