#!/bin/bash
# LectureCapture のインストーラ（macOS 15 以降）
#
# いちばん簡単な使い方（ターミナルに貼り付けて実行）:
#   curl -fsSL https://raw.githubusercontent.com/k16kgw/screen_capture/main/install.sh | bash
#
# GitHub Releases の最新版（ビルド済み・ユニバーサル）をダウンロードして
# /Applications（書き込めなければ ~/Applications）に入れ、起動する。
# curl で取得したファイルには隔離属性が付かないため、「開発元を検証できません」の警告は出ない。
# 配布版がまだ無いときは、ソースからビルドする（Command Line Tools が必要）。
#
# オプション（curl … | bash -s -- <オプション> の形で渡す）:
#   --version X.Y.Z   指定した版を入れる（既定: 最新版）
#   --source          配布版を使わず、ソースからビルドして入れる
#   --zip FILE        手元の LectureCapture-*.zip から入れる（オフライン用）
#   --dest DIR        インストール先（既定: /Applications または ~/Applications）
#   --no-open         インストール後に起動しない
#   --uninstall       アプリを削除し、画面収録・アクセシビリティの許可を取り消す
#   -h, --help        この説明を表示
#
# 処理全体を main 関数に入れているのは、curl | bash で途中までしか届かなかった場合に
# 中途半端に実行されないようにするため。
set -euo pipefail

REPO="${LC_REPO:-k16kgw/screen_capture}"
APP_NAME="LectureCapture"
BUNDLE_ID="local.lecturecapture.app"
MIN_MACOS_MAJOR=15

VERSION=""
FROM_SOURCE=0
ZIP_FILE=""
DEST_DIR=""
OPEN_AFTER=1
UNINSTALL=0
WORK=""

if [[ -t 1 ]]; then
  BOLD=$'\033[1m'; RED=$'\033[31m'; YEL=$'\033[33m'; GRN=$'\033[32m'; RST=$'\033[0m'
else
  BOLD=""; RED=""; YEL=""; GRN=""; RST=""
fi
step() { printf '%s==> %s%s\n' "$BOLD" "$*" "$RST"; }
warn() { printf '%s注意: %s%s\n' "$YEL" "$*" "$RST" >&2; }
die()  { printf '%sエラー: %s%s\n' "$RED" "$*" "$RST" >&2; exit 1; }

usage() {
  sed -n '2,20p' "${BASH_SOURCE[0]:-}" 2>/dev/null | sed 's/^# \{0,1\}//' \
    || echo "使い方: install.sh [--version X.Y.Z] [--source] [--zip FILE] [--dest DIR] [--no-open] [--uninstall]"
}

parse_args() {
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --version) [[ $# -ge 2 ]] || die "--version には版を指定してください（例: 0.2.0）"; VERSION="${2#v}"; shift 2 ;;
      --source)  FROM_SOURCE=1; shift ;;
      --zip)     [[ $# -ge 2 ]] || die "--zip には zip ファイルを指定してください"; ZIP_FILE="$2"; shift 2 ;;
      --dest)    [[ $# -ge 2 ]] || die "--dest にはフォルダを指定してください"; DEST_DIR="$2"; shift 2 ;;
      --no-open) OPEN_AFTER=0; shift ;;
      --uninstall) UNINSTALL=1; shift ;;
      -h|--help) usage; exit 0 ;;
      *) die "不明なオプション: $1（--help で使い方を表示）" ;;
    esac
  done
}

check_macos() {
  [[ "$(uname -s)" == "Darwin" ]] || die "LectureCapture は macOS 専用です。"
  local ver major
  ver="$(sw_vers -productVersion)"
  major="${ver%%.*}"
  if (( major < MIN_MACOS_MAJOR )); then
    die "macOS ${MIN_MACOS_MAJOR} 以降が必要です（この Mac: ${ver}）。"
  fi
}

choose_dest() {
  if [[ -n "$DEST_DIR" ]]; then
    mkdir -p "$DEST_DIR"
  elif [[ -w /Applications ]]; then
    DEST_DIR="/Applications"
  else
    DEST_DIR="$HOME/Applications"
    mkdir -p "$DEST_DIR"
    warn "/Applications に書き込めないため、$DEST_DIR に入れます。"
  fi
}

# --- 入手したアプリの場所を NEW_APP に入れる -------------------------------------

unpack_zip() {
  local zip="$1"
  mkdir -p "$WORK/unzip"
  ditto -x -k "$zip" "$WORK/unzip" || die "zip を展開できません: $zip"
  NEW_APP="$(find "$WORK/unzip" -maxdepth 2 -name "$APP_NAME.app" -type d | head -1)"
  [[ -n "$NEW_APP" ]] || die "zip の中に $APP_NAME.app がありません: $zip"
}

download_release() {
  local url
  if [[ -n "$VERSION" ]]; then
    url="https://github.com/$REPO/releases/download/v$VERSION/$APP_NAME-$VERSION.zip"
  else
    url="https://github.com/$REPO/releases/latest/download/$APP_NAME.zip"
  fi
  step "配布版をダウンロード: $url"
  curl -fL --retry 2 --progress-bar -o "$WORK/$APP_NAME.zip" "$url" || return 1
  unpack_zip "$WORK/$APP_NAME.zip"
}

need_build_tools() {
  if ! xcode-select -p >/dev/null 2>&1 || ! command -v swift >/dev/null 2>&1; then
    die "ソースからのビルドには Command Line Tools が必要です。
  次を実行してインストールし、完了後にもう一度このスクリプトを実行してください:
    xcode-select --install"
  fi
}

build_from_source() {
  need_build_tools
  local here="" src
  # curl | bash のとき BASH_SOURCE は空。その場合はカレントディレクトリを使わず、必ず clone する。
  if [[ -n "${BASH_SOURCE[0]:-}" ]]; then
    here="$(cd "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd || true)"
  fi
  if [[ -n "$here" && -f "$here/Package.swift" && -x "$here/scripts/build_app.sh" && -z "$VERSION" ]]; then
    src="$here"                     # リポジトリ内から実行された場合はそのまま使う
    step "ソースからビルド: $src"
  else
    src="$WORK/src"
    step "ソースを取得: https://github.com/$REPO"
    if [[ -n "$VERSION" ]]; then
      git clone --quiet --depth 1 --branch "v$VERSION" "https://github.com/$REPO.git" "$src" \
        || die "v$VERSION のソースを取得できません。"
    else
      git clone --quiet --depth 1 "https://github.com/$REPO.git" "$src" || die "ソースを取得できません。"
    fi
    step "ビルド（数分かかります）"
  fi
  "$src/scripts/build_app.sh" release
  NEW_APP="$src/build/$APP_NAME.app"
  [[ -d "$NEW_APP" ]] || die "ビルドに失敗しました。"
}

obtain_app() {
  if [[ -n "$ZIP_FILE" ]]; then
    [[ -f "$ZIP_FILE" ]] || die "ファイルがありません: $ZIP_FILE"
    step "手元の zip から入れます: $ZIP_FILE"
    unpack_zip "$ZIP_FILE"
  elif (( FROM_SOURCE )); then
    build_from_source
  elif ! download_release; then
    if [[ -n "$VERSION" ]]; then
      die "v$VERSION の配布版が見つかりません。--source を付けるとソースからビルドします。"
    fi
    warn "配布版が見つからないため、ソースからビルドします。"
    build_from_source
  fi
  codesign --verify --strict "$NEW_APP" 2>/dev/null || die "アプリの署名を検証できません: $NEW_APP"
}

# --- インストール -----------------------------------------------------------------

# ad-hoc 署名では暗黙の要件として「# designated => cdhash H"…"」と出力される。
# 読めない場合（未署名・壊れたバンドル）は空文字を返し、呼び出し側で安全側（リセット）に倒す。
designated_requirement() {
  { codesign -d -r- "$1" 2>/dev/null || true; } | sed -nE 's/^(# )?designated => //p'
}

quit_running_app() {
  if pgrep -x "$APP_NAME" >/dev/null 2>&1; then
    step "起動中の $APP_NAME を終了します"
    osascript -e "tell application id \"$BUNDLE_ID\" to quit" >/dev/null 2>&1 || pkill -x "$APP_NAME" || true
    sleep 1
  fi
}

reset_permissions() {
  tccutil reset ScreenCapture "$BUNDLE_ID" >/dev/null 2>&1 || true
  tccutil reset Accessibility "$BUNDLE_ID" >/dev/null 2>&1 || true
}

install_app() {
  local target="$DEST_DIR/$APP_NAME.app" had_old=0 old_req="" new_req
  new_req="$(designated_requirement "$NEW_APP")"
  if [[ -d "$target" ]]; then
    had_old=1
    old_req="$(designated_requirement "$target")"
    quit_running_app
    rm -rf "$target" || die "古い版を削除できません: $target"
  fi
  step "インストール: $target"
  ditto "$NEW_APP" "$target"
  xattr -dr com.apple.quarantine "$target" 2>/dev/null || true
  INSTALLED_APP="$target"

  # 署名が変わると、システム設定ではオンに見えても許可が効かなくなる（ad-hoc 署名の版を更新した場合など）。
  # 古い許可を消しておき、初回起動時に正しく許可し直せるようにする。
  if (( had_old )) && [[ -z "$old_req" || "$old_req" != "$new_req" ]]; then
    reset_permissions
    PERMS_RESET=1
  fi
}

print_next_steps() {
  local ver
  ver="$(defaults read "$INSTALLED_APP/Contents/Info" CFBundleShortVersionString 2>/dev/null || echo '?')"
  printf '\n%s%s %s をインストールしました。%s\n' "$GRN$BOLD" "$APP_NAME" "$ver" "$RST"
  if (( ${PERMS_RESET:-0} )); then
    echo "署名が変わったため、画面収録・アクセシビリティの許可をリセットしました。"
  fi
  cat <<'EOF'

初回だけ、次の権限を許可してください:
  1. ［録画］画面の「画面収録」で［許可をリクエスト］を押し、
     システム設定 › プライバシーとセキュリティ › 画面とシステムオーディオ収録 で
     LectureCapture をオンにして、［LectureCapture を再起動］を押す。
  2. （任意）同じ画面の「アクセシビリティ」もオンにすると、ボタン名入りの字幕と
     文字入力位置へのズームが使えます。

更新するときは、同じコマンドをもう一度実行してください。
EOF
}

uninstall() {
  local removed=0 dir
  quit_running_app
  for dir in ${DEST_DIR:+"$DEST_DIR"} /Applications "$HOME/Applications"; do
    if [[ -d "$dir/$APP_NAME.app" ]]; then
      rm -rf "$dir/$APP_NAME.app" && echo "削除しました: $dir/$APP_NAME.app"
      removed=1
    fi
  done
  reset_permissions
  echo "画面収録・アクセシビリティの許可を取り消しました。"
  (( removed )) || echo "$APP_NAME.app は見つかりませんでした。"
  echo "録画したプロジェクト（*.lecturecapture）と設定（defaults の $BUNDLE_ID）は残しています。"
  echo "設定も消す場合: defaults delete $BUNDLE_ID"
}

main() {
  parse_args "$@"
  check_macos
  if (( UNINSTALL )); then
    uninstall
    return
  fi
  choose_dest
  WORK="$(mktemp -d "${TMPDIR:-/tmp}/lecturecapture-install.XXXXXX")"
  trap 'rm -rf "$WORK"' EXIT
  obtain_app
  install_app
  print_next_steps
  if (( OPEN_AFTER )); then
    open "$INSTALLED_APP" || warn "起動できませんでした。Finder から $INSTALLED_APP を開いてください。"
  fi
}

main "$@"
