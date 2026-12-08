#!/usr/bin/env bash
set -euo pipefail

LABEL="com.msw-bg-throttle.agent"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
SRC_PATH="$SCRIPT_DIR/msw_bg_throttle.swift"
BIN_PATH="$SCRIPT_DIR/msw-bg-throttle"
LAUNCH_AGENTS_DIR="$HOME/Library/LaunchAgents"
PLIST_PATH="$LAUNCH_AGENTS_DIR/${LABEL}.plist"
LOGS_DIR="$HOME/Library/Logs"
if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "오류: macOS 전용 도구입니다." >&2
  exit 1
fi

if ! command -v swiftc >/dev/null 2>&1; then
  echo "오류: swiftc 를 찾을 수 없습니다." >&2
  echo "터미널에서 아래 명령어로 Command Line Tools 를 먼저 설치해 주세요:" >&2
  echo "  xcode-select --install" >&2
  exit 1
fi

if [[ ! -f "$SRC_PATH" ]]; then
  echo "오류: 소스 파일을 찾을 수 없습니다: $SRC_PATH" >&2
  exit 1
fi

mkdir -p "$LAUNCH_AGENTS_DIR" "$LOGS_DIR"
tmp_bin=""
tmp_plist=""
cleanup() {
  if [[ -n "$tmp_bin" ]]; then rm -f "$tmp_bin"; fi
  if [[ -n "$tmp_plist" ]]; then rm -f "$tmp_plist"; fi
}
trap cleanup EXIT

echo "1/4 Swift 데몬 컴파일 중 (swiftc -O -swift-version 5)..."
tmp_bin="$(mktemp "${BIN_PATH}.XXXXXX")"
swiftc -O -swift-version 5 "$SRC_PATH" -o "$tmp_bin"

echo "2/4 LaunchAgent 등록 파일 생성 중..."
tmp_plist="$(mktemp "${PLIST_PATH}.XXXXXX")"
/usr/bin/plutil -create xml1 "$tmp_plist"
/usr/bin/plutil -insert Label -string "$LABEL" "$tmp_plist"
/usr/bin/plutil -insert ProgramArguments -array "$tmp_plist"
/usr/bin/plutil -insert ProgramArguments.0 -string "$BIN_PATH" "$tmp_plist"
/usr/bin/plutil -insert RunAtLoad -bool YES "$tmp_plist"
/usr/bin/plutil -insert KeepAlive -bool YES "$tmp_plist"

echo "3/4 plist 문법 검증 및 설치 중..."
/usr/bin/plutil -lint "$tmp_plist"
mv -f "$tmp_bin" "$BIN_PATH"
mv -f "$tmp_plist" "$PLIST_PATH"

echo "4/4 LaunchAgent 다시 불러오기 및 상태 확인 중..."
"$SCRIPT_DIR/control.sh" restart
