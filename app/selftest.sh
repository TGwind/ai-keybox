#!/bin/sh
# SPDX-FileCopyrightText: 2026 TGwind
# SPDX-License-Identifier: MIT
# 用假数据测桌面软件，从一台没设置过的 Mac 开始，不碰真实密文，不弹窗。用法：[KNOKEY_LANG=en] sh app/selftest.sh [放界面图片的目录]
T=$(mktemp -d); export KNOKEY_LANG="${KNOKEY_LANG:-zh}"; export KNOKEY_PREFS="knokey.selftest.$$"; trap 'rm -rf "$T"; defaults delete "$KNOKEY_PREFS" 2>/dev/null; rm -f "$HOME/Library/Preferences/$KNOKEY_PREFS.plist"' EXIT
OUT=${1:-$T/pics}; mkdir -p "$OUT" "$T/fake" "$T/home/.claude"; OUT=$(cd "$OUT" && pwd)
printf '# 原来的规矩\n' > "$T/home/.claude/CLAUDE.md"
export KNOKEY_BOX="$T/box" KNOKEY_KEYS="$T/keys" KNOKEY_HOME="$T/home" KNOKEY_FAKE="$T/fake" KNOKEY_SNAP="$OUT"
sh "$(dirname "$0")/build.sh" "$T" debug && "$T/AI-KeyBox.app/Contents/MacOS/AI KeyBox" -AppleLanguages "($([ "$KNOKEY_LANG" = en ] && echo en || echo zh-Hans))"
