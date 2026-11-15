#!/bin/zsh
# figs/ のアイコン画像（正方形PNG。白背景・透過のどちらでも可）から、アプリアイコン Resources/AppIcon.icns を作る。
#   使い方: scripts/make_icon.sh [元画像.png]
# 外側の白を透明にし、macOS標準の余白（1024中824）に配置して、各サイズを含む .icns に変換する。
set -euo pipefail
cd "$(dirname "$0")/.."
# 引数がなければ figs/ 内の最も新しい PNG を使う
SRC="${1:-$(ls -t figs/*.png | head -1)}"
echo "元画像: $SRC"
swift scripts/make_icon.swift "$SRC" Resources/AppIcon.png
SET="$(mktemp -d)/AppIcon.iconset"
mkdir -p "$SET"
for s in 16 32 128 256 512; do
  sips -z $s $s Resources/AppIcon.png --out "$SET/icon_${s}x${s}.png" >/dev/null
  d=$((s * 2))
  sips -z $d $d Resources/AppIcon.png --out "$SET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$SET" -o Resources/AppIcon.icns
rm -rf "$(dirname "$SET")"
echo "作成しました: Resources/AppIcon.icns"
