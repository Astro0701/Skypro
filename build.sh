#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

APP="SkyDriver.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp Info.plist "$APP/Contents/Info.plist"

echo "[1/4] Compiling SkyDriver.app (ARM64 -O3 200Hz RT + behind-mirror + Mode 1 / Mode 2)..."
/usr/bin/clang -arch arm64 -fno-objc-arc -fblocks -O3 -mcpu=apple-m1 -mmacosx-version-min=13.0 \
  -Wall -Wextra -Wno-unused-function -Wno-deprecated-declarations \
  -framework Cocoa -framework QuartzCore -framework ApplicationServices -framework CoreGraphics -framework IOKit \
  -o "$APP/Contents/MacOS/SkyDriver" SkyDriver.m sd_e2e_test.m

echo "[2/4] Compiling SkyDriverHIDBridge (ARM64 -O3 Mode 2 Karabiner v9 root bridge)..."
/usr/bin/clang -arch arm64 -O3 -mcpu=apple-m1 -mmacosx-version-min=13.0 \
  -Wall -Wextra \
  -o SkyDriverHIDBridge SkyDriverHIDBridge.c
cp SkyDriverHIDBridge "$APP/Contents/MacOS/SkyDriverHIDBridge"
chmod +x SkyDriverHIDBridge "$APP/Contents/MacOS/SkyDriverHIDBridge"

echo "[3/4] Generating deep-navy pilot-plane icon & bundling resources..."
if [[ -f "generate_icons.swift" ]]; then
  if [[ ! -f "AppIcon.icns" || "generate_icons.swift" -nt "AppIcon.icns" ]]; then
    swift generate_icons.swift .
    iconutil -c icns AppIcon.iconset -o AppIcon.icns
    rm -rf AppIcon.iconset preview_appicon.png preview_menubar.png
  fi
fi
if [[ -f "AppIcon.icns" ]]; then
  cp AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
fi
cp install_mode2a_vhid.sh "$APP/Contents/Resources/"
chmod +x "$APP/Contents/Resources/install_mode2a_vhid.sh"
cp com.skydriver.hidbridge.plist "$APP/Contents/Resources/"
cp com.skydriver.karabiner-vhid-daemon.plist "$APP/Contents/Resources/"
cp HID_MODES.md "$APP/Contents/Resources/"
if [[ -f "Karabiner-DriverKit-VirtualHIDDevice-9.0.0.pkg" ]]; then
  cp "Karabiner-DriverKit-VirtualHIDDevice-9.0.0.pkg" "$APP/Contents/Resources/"
fi

echo "[4/4] Signing..."
CODESIGN_ID="${CODESIGN_ID:-}"
if [[ -n "$CODESIGN_ID" ]] && security find-identity -v -p codesigning 2>/dev/null | grep -q "$CODESIGN_ID"; then
  codesign -f -s "$CODESIGN_ID" --options runtime SkyDriverHIDBridge
  codesign -f -s "$CODESIGN_ID" --options runtime "$APP/Contents/MacOS/SkyDriverHIDBridge"
  codesign -f -s "$CODESIGN_ID" --options runtime "$APP"
  codesign --verify --deep --strict --verbose=2 "$APP"
else
  echo "No CODESIGN_ID identity available on this host; falling back to ad-hoc codesign (-)"
  codesign -f -s - SkyDriverHIDBridge
  codesign -f -s - "$APP/Contents/MacOS/SkyDriverHIDBridge"
  codesign -f -s - "$APP"
fi

echo "Built: $(pwd)/$APP and $(pwd)/SkyDriverHIDBridge"
