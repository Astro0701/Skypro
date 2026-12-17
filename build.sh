#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

APP="SkyPro.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp resources/Info.plist "$APP/Contents/Info.plist"

echo "[1/4] Compiling SkyPro.app (ARM64 -O3 200Hz RT + behind-mirror + Kernel Virtual HID)..."
/usr/bin/clang -arch arm64 -fno-objc-arc -fblocks -O3 -mcpu=apple-m1 -mmacosx-version-min=13.0 \
  -Wall -Wextra -Wno-unused-function -Wno-deprecated-declarations \
  -Isrc/common -Isrc/app \
  -framework Cocoa -framework QuartzCore -framework ApplicationServices -framework CoreGraphics -framework IOKit \
  -o "$APP/Contents/MacOS/SkyPro" \
  src/app/main.m \
  src/app/sd_state.m \
  src/app/sd_skylight.m \
  src/app/sd_mirror.m \
  src/app/sd_vhid_client.m \
  src/app/sd_hid_relay.m \
  src/app/sd_event_tap.m \
  src/app/sd_control_socket.m \
  src/app/sd_ui_views.m \
  src/app/sd_app_delegate.m \
  tests/sd_e2e_test.m

echo "[2/4] Compiling SkyProHIDBridge (ARM64 -O3 Karabiner v9 root bridge)..."
/usr/bin/clang -arch arm64 -O3 -mcpu=apple-m1 -mmacosx-version-min=13.0 \
  -Wall -Wextra \
  -Isrc/common \
  -o SkyProHIDBridge src/bridge/SkyProHIDBridge.c
cp SkyProHIDBridge "$APP/Contents/MacOS/SkyProHIDBridge"
chmod +x SkyProHIDBridge "$APP/Contents/MacOS/SkyProHIDBridge"

echo "[3/4] Generating icon (if needed) & bundling resources..."
if [[ -f "scripts/generate_icons.swift" ]]; then
  if [[ ! -f "resources/AppIcon.icns" || "${REGEN_ICON:-0}" == "1" ]]; then
    swift scripts/generate_icons.swift resources
    iconutil -c icns resources/AppIcon.iconset -o resources/AppIcon.icns
    rm -rf resources/AppIcon.iconset resources/preview_appicon.png resources/preview_menubar.png
  fi
fi
if [[ -f "resources/AppIcon.icns" ]]; then
  cp resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
fi
cp scripts/install_vhid.sh "$APP/Contents/Resources/install_vhid.sh"
cp scripts/uninstall_vhid.sh "$APP/Contents/Resources/uninstall_vhid.sh"
chmod +x "$APP/Contents/Resources/install_vhid.sh" "$APP/Contents/Resources/uninstall_vhid.sh"
cp docs/KERNEL_VHID.md "$APP/Contents/Resources/KERNEL_VHID.md"
if [[ -f "Karabiner-DriverKit-VirtualHIDDevice-9.0.0.pkg" ]]; then
  cp "Karabiner-DriverKit-VirtualHIDDevice-9.0.0.pkg" "$APP/Contents/Resources/"
fi

echo "[4/4] Signing..."
CODESIGN_ID="${CODESIGN_ID:-}"
if [[ -n "$CODESIGN_ID" ]] && security find-identity -v -p codesigning 2>/dev/null | grep -q "$CODESIGN_ID"; then
  codesign -f -s "$CODESIGN_ID" --options runtime SkyProHIDBridge
  codesign -f -s "$CODESIGN_ID" --options runtime "$APP/Contents/MacOS/SkyProHIDBridge"
  codesign -f -s "$CODESIGN_ID" --options runtime "$APP"
  codesign --verify --deep --strict --verbose=2 "$APP"
else
  echo "No CODESIGN_ID identity available on this host; falling back to ad-hoc codesign (-)"
  codesign -f -s - SkyProHIDBridge
  codesign -f -s - "$APP/Contents/MacOS/SkyProHIDBridge"
  codesign -f -s - "$APP"
fi

echo "Built: $(pwd)/$APP and $(pwd)/SkyProHIDBridge"
