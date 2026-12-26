#!/bin/sh
# 编译 Knokey.app。用法：sh app/build.sh <输出目录> [debug]，装进「应用程序」就写 /Applications
set -e
cd "$(dirname "$0")"
APP="$1/Knokey.app"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
FLAGS="-O"; SRC="Knokey.swift Vault.swift"
[ "$2" = debug ] && { FLAGS="-Onone -D DEBUG"; SRC="Knokey.swift Vault.swift SelfTest.swift"; }
swiftc $FLAGS -swift-version 5 -enable-bare-slash-regex -parse-as-library -target arm64-apple-macos15.0 $SRC -o "$APP/Contents/MacOS/Knokey"
cp icon.icns "$APP/Contents/Resources/icon.icns"
cat > "$APP/Contents/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>Knokey</string>
<key>CFBundleDisplayName</key><string>Knokey</string>
<key>CFBundleIdentifier</key><string>io.github.tgwind.knokey</string>
<key>CFBundleExecutable</key><string>Knokey</string>
<key>CFBundleIconFile</key><string>icon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>CFBundleDevelopmentRegion</key><string>zh_CN</string>
<key>LSMinimumSystemVersion</key><string>15.0</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
P
codesign --force --sign - "$APP" 2>/dev/null
echo "已编译：$APP"
