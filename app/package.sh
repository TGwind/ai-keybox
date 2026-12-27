#!/bin/sh
# SPDX-FileCopyrightText: 2026 TGwind
# SPDX-License-Identifier: MIT
# 打安装包 dist/AI-KeyBox-<版本>.dmg。用法：sh app/package.sh
# 正式发售要先设两个变量，缺了也能打包，但别人的 Mac 打开时会被系统拦下：
#   KNOKEY_SIGN    钥匙串里的证书名，形如 Developer ID Application: 名字 (团队号)
#   KNOKEY_NOTARY  公证用的钥匙串条目名，先用 xcrun notarytool store-credentials 建好
set -e
cd "$(dirname "$0")/.."
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT; mkdir -p "$T/dmg" dist
sh app/build.sh "$T/dmg"
ln -s /Applications "$T/dmg/Applications"
V=$(defaults read "$T/dmg/AI-KeyBox.app/Contents/Info" CFBundleShortVersionString); OUT="dist/AI-KeyBox-$V.dmg"
hdiutil create -quiet -ov -fs HFS+ -format UDZO -volname "AI KeyBox" -srcfolder "$T/dmg" "$OUT"
[ -n "$KNOKEY_SIGN" ] && codesign --force --timestamp --sign "$KNOKEY_SIGN" "$OUT"
if [ -n "$KNOKEY_NOTARY" ]; then xcrun notarytool submit "$OUT" --keychain-profile "$KNOKEY_NOTARY" --wait && xcrun stapler staple "$OUT"
else echo "提醒：没有公证，只能在自己的 Mac 上用，还不能发给别人。"; fi
echo "已打包：$OUT"
