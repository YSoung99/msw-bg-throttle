#!/usr/bin/env bash
set -euo pipefail

LABEL="com.msw-bg-throttle.agent"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
SRC_PATH="$SCRIPT_DIR/msw_bg_throttle.swift"
BIN_PATH="$SCRIPT_DIR/msw-bg-throttle"
LAUNCH_AGENTS_DIR="$HOME/Library/LaunchAgents"
PLIST_PATH="$LAUNCH_AGENTS_DIR/${LABEL}.plist"
LOGS_DIR="$HOME/Library/Logs"
LOG_PATH="$LOGS_DIR/msw-bg-throttle.log"

xml_escape() {
  local s="$1"
  s="${s//&/&amp;}"
  s="${s//</&lt;}"
  s="${s//>/&gt;}"
  printf '%s' "$s"
}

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

echo "1/4 Swift 데몬 컴파일 중..."
swiftc -O -swift-version 5 "$SRC_PATH" -o "$BIN_PATH"
chmod +x "$SCRIPT_DIR/control.sh"

echo "2/4 LaunchAgent 등록 파일 생성 중..."
mkdir -p "$LAUNCH_AGENTS_DIR" "$LOGS_DIR"

ESCAPED_BIN="$(xml_escape "$BIN_PATH")"
ESCAPED_LOG="$(xml_escape "$LOG_PATH")"

cat > "$PLIST_PATH" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>${LABEL}</string>
  <key>ProgramArguments</key>
  <array>
    <string>${ESCAPED_BIN}</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
  <key>KeepAlive</key>
  <true/>
  <key>StandardOutPath</key>
  <string>${ESCAPED_LOG}</string>
  <key>StandardErrorPath</key>
  <string>${ESCAPED_LOG}</string>
</dict>
</plist>
EOF

echo "3/4 plist 문법 검증 중..."
plutil -lint "$PLIST_PATH"

echo "4/4 LaunchAgent 시작 및 상태 확인 중..."
"$SCRIPT_DIR/control.sh" start
