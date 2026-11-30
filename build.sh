#!/bin/bash
# IPAHelper 一键编译脚本 —— 用系统 swiftc 把 SwiftUI 源码编成原生 .app
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
SRC="$ROOT/Sources"
BUILD="$ROOT/Build"
APP="$ROOT/IPAHelper.app"
MACOS="$APP/Contents/MacOS"
RESOURCES="$APP/Contents/Resources"

echo "==> 清理旧产物"
rm -rf "$APP"
mkdir -p "$MACOS" "$RESOURCES"

echo "==> 编译 SwiftUI 源码（swiftc, arm64，纯原生零 Python 依赖）"
/usr/bin/swiftc \
    -module-cache-path "$BUILD/.modulecache" \
    -target arm64-apple-macosx13.0 \
    -parse-as-library \
    -emit-executable \
    "$SRC/IPAHelperApp.swift" \
    "$SRC/AppState.swift" \
    "$SRC/Engine.swift" \
    "$SRC/Theme.swift" \
    "$SRC/DeviceStore.swift" \
    "$SRC/DeviceSettingsPanel.swift" \
    "$SRC/AdvancedSettingsPanel.swift" \
    "$SRC/AppStoreSearch.swift" \
    "$SRC/SearchPanel.swift" \
    "$SRC/USBMux.swift" \
    "$SRC/NativeDumpTool.swift" \
    "$SRC/USBManager.swift" \
    "$SRC/DumpManager.swift" \
    "$SRC/DumpPanel.swift" \
    "$SRC/ContentView.swift" \
    -o "$MACOS/IPAHelper"

echo "==> 写入 Info.plist 与图标"
cp "$BUILD/Info.plist" "$APP/Contents/Info.plist"
chmod 644 "$APP/Contents/Info.plist"
if [ -f "$BUILD/AppIcon.icns" ]; then
    cp "$BUILD/AppIcon.icns" "$RESOURCES/AppIcon.icns"
    chmod 644 "$RESOURCES/AppIcon.icns"
fi

echo "==> 内嵌引擎与砸壳组件（零外部依赖）"
cp "$BUILD/ipadecrypt_arm64" "$RESOURCES/ipadecrypt_arm64"
chmod 755 "$RESOURCES/ipadecrypt_arm64"
cp "$BUILD/unfaird-rootless.deb" "$RESOURCES/unfaird-rootless.deb"
if [ -f "$BUILD/ipatool" ]; then
    cp "$BUILD/ipatool" "$RESOURCES/ipatool"
    chmod 755 "$RESOURCES/ipatool"
fi

echo "==> Ad-hoc 签名 .app"
/usr/bin/codesign --force --deep --sign - "$APP" 2>/dev/null || true

echo "==> 完成: $APP"
echo "    双击即可运行。引擎: $($RESOURCES/ipadecrypt_arm64 --version 2>&1 | head -1)"
