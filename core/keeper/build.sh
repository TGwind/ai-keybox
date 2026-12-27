#!/bin/sh
# SPDX-FileCopyrightText: 2026 TGwind
# SPDX-License-Identifier: MIT
# 重新编译授权小程序。平时不要运行：内容一变，已有的授权要重新打开一次。
# 用法：sh core/keeper/build.sh <输出文件> [debug]；app/build.sh 第一次编译时会自动运行。
set -e
OUT=$(cd "$(dirname "$1")" && pwd)/$(basename "$1"); cd "$(dirname "$0")"; T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
cat > "$T/i.plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>CFBundleName</key><string>AI KeyBox</string><key>CFBundleIdentifier</key><string>io.github.tgwind.knokey.grant</string></dict></plist>
P
F="-O"; [ "$2" = debug ] && F="-Onone -D DEBUG"
swiftc $F -swift-version 5 -parse-as-library -target arm64-apple-macos15.0 ../Age.swift ../Lang.swift ../English.swift Keeper.swift -o "$T/k" -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker "$T/i.plist" 2>&1 | grep 'error:' || true
[ "$2" = debug ] || strip -x "$T/k"
codesign --force --options runtime --timestamp=none --identifier io.github.tgwind.knokey.grant --sign - "$T/k" 2>/dev/null
mv "$T/k" "$OUT"
