#!/bin/zsh
set -euo pipefail

ROOT="${0:A:h}"
APP="$ROOT/Topolino Güç Dengesi BM.app"
CONTENTS="$APP/Contents"
mkdir -p "$CONTENTS/MacOS" "$CONTENTS/Resources" /private/tmp/topolino-swift-module-cache

cat > "$CONTENTS/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleExecutable</key><string>AmiTopolinoCANMonitor</string>
  <key>CFBundleIdentifier</key><string>local.topolino.gucdengesi.bm</string>
  <key>CFBundleName</key><string>Topolino Güç Dengesi BM</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleSupportedPlatforms</key><array><string>MacOSX</string></array>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleVersion</key><string>9</string>
  <key>CFBundleShortVersionString</key><string>0.9</string>
  <key>NSBluetoothAlwaysUsageDescription</key><string>vLinker BM adaptöründen sessiz CAN verisi almak için Bluetooth erişimi gerekir.</string>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
print -n 'APPL????' > "$CONTENTS/PkgInfo"

DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
CLANG_MODULE_CACHE_PATH=/private/tmp/topolino-swift-module-cache \
  /usr/bin/xcrun swiftc -swift-version 5 -parse-as-library -framework AppKit \
  -framework Combine -framework SwiftUI -framework CoreBluetooth \
  "$ROOT/MyCitroenPort/Sources/AmiCANDecoder.swift" \
  "$ROOT/MyCitroenPort/Sources/BMCanConnection.swift" \
  "$ROOT/MyCitroenPort/Sources/BMLiveMonitor.swift" \
  "$ROOT/MacApp/TopolinoConnectMac.swift" \
  -o "$CONTENTS/MacOS/AmiTopolinoCANMonitor"

/usr/bin/codesign --force --deep --sign - "$APP"
printf '%s\n' "$APP"
