#!/bin/sh
# SPDX-FileCopyrightText: 2026 TGwind
# SPDX-License-Identifier: MIT
# 编译 AI-KeyBox.app。用法：sh app/build.sh <输出目录> [debug]
# 设了 KNOKEY_SIGN（钥匙串里的 Developer ID 证书名）就正式签名，没设就用本机临时签名。
set -e
cd "$(dirname "$0")"
VERSION=1.8.0; BUILD=11
APP="$1/AI-KeyBox.app"; mkdir -p "$1"; T=$(mktemp -d "$1/.build.XXXXXX"); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/AI-KeyBox.app/Contents/MacOS" "$T/AI-KeyBox.app/Contents/Resources" "$T/AI-KeyBox.app/Contents/Helpers"; C="$T/AI-KeyBox.app/Contents"
FLAGS="-O"; SRC="Knokey.swift Setup.swift Settings.swift Vault.swift ../core/Dialog.swift ../core/Age.swift ../core/Lang.swift ../core/English.swift"
CORE="../core/Dialog.swift ../core/Age.swift ../core/Box.swift ../core/Ops.swift ../core/Extras.swift ../core/Grant.swift ../core/Lang.swift ../core/English.swift ../core/main.swift"
[ "$2" = debug ] && { FLAGS="-Onone -D DEBUG"; SRC="$SRC SelfTest.swift"; CORE="$CORE ../core/PressTest.swift"; }
swiftc $FLAGS -swift-version 5 -enable-bare-slash-regex -parse-as-library -target arm64-apple-macos15.0 $SRC -o "$C/MacOS/AI KeyBox" & A=$!
swiftc $FLAGS -swift-version 5 -target arm64-apple-macos15.0 $CORE -o "$C/Helpers/key" & B=$!
if [ "$2" = debug ]; then sh ../core/keeper/build.sh "$C/Helpers/AI KeyBox" debug; else
  [ -f ../core/keeper/Knokey ] || sh ../core/keeper/build.sh ../core/keeper/Knokey   # 只编译一次，以后原样带上：内容一变，已有的授权就失效
  cp ../core/keeper/Knokey "$C/Helpers/AI KeyBox"
fi
wait $A; wait $B
[ "$2" = debug ] || strip -x "$C/MacOS/AI KeyBox" "$C/Helpers/key"
cp icon.icns "$C/Resources/icon.icns"
cp ../LICENSE "$C/Resources/LICENSE"
cat > "$C/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>AI KeyBox</string>
<key>CFBundleDisplayName</key><string>AI KeyBox</string>
<key>CFBundleIdentifier</key><string>io.github.tgwind.knokey$([ "$2" = debug ] && echo .selftest)</string>
<key>CFBundleExecutable</key><string>AI KeyBox</string>
<key>CFBundleIconFile</key><string>icon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$VERSION</string>
<key>CFBundleVersion</key><string>$BUILD</string>
<key>CFBundleDevelopmentRegion</key><string>en</string>
<key>CFBundleLocalizations</key><array><string>en</string><string>zh-Hans</string></array>
<key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
<key>CFBundleURLTypes</key><array><dict><key>CFBundleURLName</key><string>io.github.tgwind.knokey</string><key>CFBundleURLSchemes</key><array><string>knokey$([ "$2" = debug ] && echo -selftest)</string></array></dict></array>
<key>LSMinimumSystemVersion</key><string>15.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSHumanReadableCopyright</key><string>Copyright © 2026 TGwind. MIT License.</string>
</dict></plist>
P
STAMP="--timestamp"; [ -n "$KNOKEY_SIGN" ] || STAMP="--timestamp=none"
[ -z "$KNOKEY_SIGN" ] || codesign --force --options runtime $STAMP --identifier io.github.tgwind.knokey.grant --sign "$KNOKEY_SIGN" "$C/Helpers/AI KeyBox"   # 有证书后认的是开发者，更新也不失效
for x in "$C/Helpers/key" "$T/AI-KeyBox.app"; do
  codesign --force --options runtime $STAMP --identifier "io.github.tgwind.knokey$([ "$x" = "$C/Helpers/key" ] && echo .key)" --sign "${KNOKEY_SIGN:--}" "$x" 2>/dev/null
done
codesign --verify --strict --deep "$T/AI-KeyBox.app"
# 整个换掉，不在原地改：正在运行的旧版不受影响
[ -e "$APP" ] && mv "$APP" "$T/old.app"
mv "$T/AI-KeyBox.app" "$APP"
echo "已编译：$APP"
