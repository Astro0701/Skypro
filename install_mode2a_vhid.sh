#!/bin/bash
# install_mode2a_vhid.sh — 一键安装/启用 SkyDriver 模式二A（Karabiner 内核虚拟 HID，免关 SIP）
# 用法：sudo ./install_mode2a_vhid.sh [--skip-activate] [本地 .pkg 路径]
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

if [[ "$(id -u)" -ne 0 ]]; then
  echo "请使用 sudo 运行：sudo $0"
  exit 1
fi

echo "=== [1/4] 检查/安装 Karabiner-DriverKit-VirtualHIDDevice v${PKG_VER}（免关 SIP） ==="
if [[ ! -x "$KARABINER_DAEMON" || ! -x "$KARABINER_MGR" ]]; then
  PKG_LOCAL=""
  if [[ -n "$PKG_ARG" && -f "$PKG_ARG" ]]; then
    PKG_LOCAL="$PKG_ARG"
  elif [[ -f "$DIR/$PKG_NAME" ]]; then
    PKG_LOCAL="$DIR/$PKG_NAME"
  elif [[ -f "$DIR/../Resources/$PKG_NAME" ]]; then
    PKG_LOCAL="$DIR/../Resources/$PKG_NAME"
  else
    PKG_LOCAL="/tmp/${PKG_NAME}"
    echo "正在下载官方公证安装包：${PKG_URL}"
    curl -fL --retry 2 "$PKG_URL" -o "$PKG_LOCAL"
  fi
  echo "正在安装 ${PKG_LOCAL}..."
  installer -pkg "$PKG_LOCAL" -target /
else
  echo "已检测到 Karabiner VirtualHIDDevice，跳过 pkg 安装。"
fi

echo "=== [2/4] DriverKit 系统扩展激活 ==="
if [[ "$SKIP_ACTIVATE" -eq 0 ]]; then
  echo "正在请求激活 DriverKit 系统扩展..."
  "$KARABINER_MGR" activate || true
else
  echo "已指定 --skip-activate，将由 SkyDriver GUI 会话触发激活弹窗。"
fi

echo "=== [3/4] 安装并启动 Karabiner-VirtualHIDDevice-Daemon LaunchDaemon ==="
KPLIST="/Library/LaunchDaemons/com.skydriver.karabiner-vhid-daemon.plist"
cp "$DIR/com.skydriver.karabiner-vhid-daemon.plist" "$KPLIST"
chown root:wheel "$KPLIST"
chmod 644 "$KPLIST"
launchctl bootout system "$KPLIST" 2>/dev/null || true
launchctl bootstrap system "$KPLIST"
launchctl kickstart -k system/com.skydriver.karabiner-vhid-daemon || true

echo "=== [4/4] 安装并启动 SkyDriverHIDBridge LaunchDaemon ==="
BRIDGE_SRC=""
if [[ -x "$DIR/../MacOS/SkyDriverHIDBridge" ]]; then
  BRIDGE_SRC="$DIR/../MacOS/SkyDriverHIDBridge"
elif [[ -x "$DIR/SkyDriverHIDBridge" ]]; then
  BRIDGE_SRC="$DIR/SkyDriverHIDBridge"
fi
if [[ -z "$BRIDGE_SRC" ]]; then
  echo "未找到 SkyDriverHIDBridge 可执行文件，请先运行 ./build.sh"
  exit 1
fi
mkdir -p "/Library/Application Support/SkyDriver"
cp "$BRIDGE_SRC" "/Library/Application Support/SkyDriver/SkyDriverHIDBridge"
chown root:wheel "/Library/Application Support/SkyDriver/SkyDriverHIDBridge"
chmod 755 "/Library/Application Support/SkyDriver/SkyDriverHIDBridge"

BPLIST="/Library/LaunchDaemons/com.skydriver.hidbridge.plist"
cp "$DIR/com.skydriver.hidbridge.plist" "$BPLIST"
chown root:wheel "$BPLIST"
chmod 644 "$BPLIST"
launchctl bootout system "$BPLIST" 2>/dev/null || true
launchctl bootstrap system "$BPLIST"
launchctl kickstart -k system/com.skydriver.hidbridge || true

sleep 1
echo "=== 安装完成 ==="
ls -la /tmp/skydriver_vhid.sock 2>/dev/null || true
