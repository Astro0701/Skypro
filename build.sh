#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

APP="SkyPro.app"
OBJ_DIR=".build/obj"
MOD_DIR=".build/modcache"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$OBJ_DIR" "$MOD_DIR"
cp resources/Info.plist "$APP/Contents/Info.plist"

echo "[1/5] Compiling Objective-C/C real-time core engine (ARM64 -O3)..."
CORE_SRCS=(
  src/app/SkyProCoreBridge.m
  src/app/sd_state.m
  src/app/sd_skylight.m
  src/app/sd_mirror.m
  src/app/sd_vhid_client.m
  src/app/sd_hid_relay.m
  src/app/sd_event_tap.m
  src/app/sd_control_socket.m
  tests/sd_e2e_test.m
)

CORE_OBJS=()
for src in "${CORE_SRCS[@]}"; do
  base="$(basename "$src" .m)"
  obj="$OBJ_DIR/${base}.o"
  /usr/bin/clang -arch arm64 -fno-objc-arc -fblocks -O3 -mcpu=apple-m1 -mmacosx-version-min=13.0 \
    -Wall -Wextra -Wno-unused-function -Wno-deprecated-declarations \
    -Isrc/common -Isrc/app \
    -c "$src" -o "$obj"
  CORE_OBJS+=("$obj")
done

echo "[2/5] Compiling SwiftUI frontend & linking SkyPro.app..."
swiftc -O -swift-version 5 \
  -target arm64-apple-macos13.0 \
  -module-cache-path "$MOD_DIR" \
  -import-objc-header src/app/SkyProCoreBridge.h \
  -framework Cocoa \
  -framework SwiftUI \
  -framework QuartzCore \
  -framework ApplicationServices \
  -framework CoreGraphics \
  -framework IOKit \
  src/ui/PermissionDockHelper.swift \
  src/ui/SkyProViewModel.swift \
  src/ui/SkyProViews.swift \
  src/ui/SkyProAppDelegate.swift \
  src/ui/main.swift \
  "${CORE_OBJS[@]}" \
  -o "$APP/Contents/MacOS/SkyPro"

echo "[3/5] Compiling SkyProHIDBridge (ARM64 -O3 Karabiner v9 root bridge)..."
/usr/bin/clang -arch arm64 -O3 -mcpu=apple-m1 -mmacosx-version-min=13.0 \
  -Wall -Wextra \
  -Isrc/common \
  -o SkyProHIDBridge src/bridge/SkyProHIDBridge.c
cp SkyProHIDBridge "$APP/Contents/MacOS/SkyProHIDBridge"
chmod +x SkyProHIDBridge "$APP/Contents/MacOS/SkyProHIDBridge"

echo "[4/5] Bundling resources & offline Karabiner VirtualHIDDevice pkg..."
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

PKG_NAME="Karabiner-DriverKit-VirtualHIDDevice-9.0.0.pkg"
PKG_SRC=""
if [[ -f "resources/$PKG_NAME" ]]; then
  PKG_SRC="resources/$PKG_NAME"
elif [[ -f "$PKG_NAME" ]]; then
  PKG_SRC="$PKG_NAME"
elif [[ "${SKIP_BUNDLE_PKG:-0}" != "1" ]]; then
  echo "Downloading notarized $PKG_NAME for offline bundling..."
  curl -fL --retry 3 "https://github.com/pqrs-org/Karabiner-DriverKit-VirtualHIDDevice/raw/main/dist/$PKG_NAME" -o "resources/$PKG_NAME"
  PKG_SRC="resources/$PKG_NAME"
fi
if [[ -n "$PKG_SRC" && -f "$PKG_SRC" ]]; then
  cp "$PKG_SRC" "$APP/Contents/Resources/$PKG_NAME"
  echo "Bundled offline driver: $APP/Contents/Resources/$PKG_NAME"
fi

echo "[5/5] Signing..."
# If CODESIGN_ID is unset, auto-select a persistent local Developer ID / Apple Development identity
# so macOS TCC permissions survive rebuilds cleanly. Pass CODESIGN_ID="-" to force ad-hoc (e.g. CI).
if [[ -z "${CODESIGN_ID+x}" ]]; then
  AUTO_ID="$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Developer ID Application:/ {print $2; exit}')"
  if [[ -z "$AUTO_ID" ]]; then
    AUTO_ID="$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Apple Development:/ {print $2; exit}')"
  fi
  CODESIGN_ID="${AUTO_ID:-}"
fi

if [[ -n "$CODESIGN_ID" && "$CODESIGN_ID" != "-" ]] && security find-identity -v -p codesigning 2>/dev/null | grep -qF "$CODESIGN_ID"; then
  echo "Signing with persistent identity: $CODESIGN_ID"
  if [[ "$CODESIGN_ID" == Developer\ ID\ Application:* ]]; then
    codesign -f -s "$CODESIGN_ID" --options runtime SkyProHIDBridge
    codesign -f -s "$CODESIGN_ID" --options runtime "$APP/Contents/MacOS/SkyProHIDBridge"
    codesign -f -s "$CODESIGN_ID" --options runtime "$APP"
  else
    codesign -f -s "$CODESIGN_ID" SkyProHIDBridge
    codesign -f -s "$CODESIGN_ID" "$APP/Contents/MacOS/SkyProHIDBridge"
    codesign -f -s "$CODESIGN_ID" "$APP"
  fi
  codesign --verify --deep --strict --verbose=2 "$APP"
else
  echo "Using ad-hoc codesign (-)"
  codesign -f -s - SkyProHIDBridge
  codesign -f -s - "$APP/Contents/MacOS/SkyProHIDBridge"
  codesign -f -s - "$APP"
fi

echo "Built: $(pwd)/$APP and $(pwd)/SkyProHIDBridge"
