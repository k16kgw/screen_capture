#!/bin/zsh
# Command Line Tools だけの環境でも Swift Testing を実行できるよう、フレームワークの検索パスを補う。
# Xcode がある環境では `swift test` だけで動く。
set -e
cd "$(dirname "$0")/.."
DEV="$(xcode-select -p)"
if [[ "$DEV" == *CommandLineTools* ]]; then
  F="$DEV/Library/Developer/Frameworks"
  L="$DEV/Library/Developer/usr/lib"
  exec swift test -Xswiftc -F"$F" -Xlinker -F"$F" -Xlinker -rpath -Xlinker "$F" -Xlinker -rpath -Xlinker "$L" "$@"
else
  exec swift test "$@"
fi
