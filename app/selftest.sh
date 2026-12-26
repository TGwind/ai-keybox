#!/bin/sh
# 用假数据测桌面软件，不碰真实密文，不弹窗。用法：sh app/selftest.sh [放界面图片的目录]
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
OUT=${1:-$T/pics}; mkdir -p "$OUT"; OUT=$(cd "$OUT" && pwd)
cd "$(dirname "$0")"; HERE=$(pwd)
export KNOKEY_BOX="$T/box" KNOKEY_BACKEND="$HERE/selftest_backend.py" KNOKEY_SNAP="$OUT"
sh build.sh "$T" debug && "$KNOKEY_BACKEND" fixture && "$T/Knokey.app/Contents/MacOS/Knokey"
