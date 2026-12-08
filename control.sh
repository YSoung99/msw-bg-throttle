#!/usr/bin/env bash
set -euo pipefail

LABEL="com.msw-bg-throttle.agent"
DOMAIN="gui/$(id -u)"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
BIN_PATH="$SCRIPT_DIR/msw-bg-throttle"
PLIST_PATH="$HOME/Library/LaunchAgents/${LABEL}.plist"
LOG_PATH="$HOME/Library/Logs/msw-bg-throttle.log"

get_daemon_pid() {
  local pid=""
  pid="$(launchctl print "$DOMAIN/$LABEL" 2>/dev/null | awk -F'= ' '/^[[:space:]]*pid = /{print $2; exit}' || true)"
  if [[ -z "$pid" ]]; then
    pid="$(pgrep -f "^${BIN_PATH}$" | head -n 1 || true)"
  fi
  echo "$pid"
}

cmd_start() {
  if [[ ! -f "$PLIST_PATH" ]]; then
    echo "오류: LaunchAgent 파일이 없습니다: $PLIST_PATH" >&2
    echo "먼저 ./install.sh 를 실행해 설치해 주세요." >&2
    exit 1
  fi
  if [[ ! -x "$BIN_PATH" ]]; then
    echo "오류: 실행 파일이 없습니다: $BIN_PATH" >&2
    echo "먼저 ./install.sh 를 실행해 빌드해 주세요." >&2
    exit 1
  fi
  launchctl bootout "$DOMAIN/$LABEL" 2>/dev/null || true
  launchctl bootstrap "$DOMAIN" "$PLIST_PATH"
  sleep 1.5
  echo "msw-bg-throttle 시작됨"
  cmd_status
}

cmd_stop() {
  if launchctl print "$DOMAIN/$LABEL" >/dev/null 2>&1; then
    launchctl bootout "$DOMAIN/$LABEL"
    sleep 0.5
    echo "msw-bg-throttle 중지됨 (메이플스토리 월드 우선순위 자동 복구)"
  else
    echo "msw-bg-throttle 는 현재 실행 중이 아닙니다."
  fi
}

cmd_restart() {
  cmd_stop
  sleep 0.5
  cmd_start
}

cmd_status() {
  local dpid
  dpid="$(get_daemon_pid)"
  if [[ -n "$dpid" ]] && ps -p "$dpid" >/dev/null 2>&1; then
    local stats
    stats="$(ps -p "$dpid" -o pid=,pcpu=,rss=,state= | awk '{printf "PID=%s CPU=%s%% MEM=%.1fMB STATE=%s", $1, $2, $3/1024, $4}')"
    echo "데몬 상태: 실행 중 ($stats)"
  else
    echo "데몬 상태: 중지됨"
  fi

  local msw_pids
  msw_pids="$(pgrep -f "MapleStory Worlds.app/Contents/MacOS/MapleStory Worlds" || true)"
  if [[ -n "$msw_pids" ]]; then
    while IFS= read -r mpid; do
      [[ -z "$mpid" ]] && continue
      local pri cpu rss mode_desc
      read -r pri cpu rss < <(ps -p "$mpid" -o pri=,pcpu=,rss=)
      if [[ "$pri" -le 10 ]]; then
        mode_desc="백그라운드 절전 중 (taskpolicy -b)"
      else
        mode_desc="일반 성능 모드 (taskpolicy -B)"
      fi
      echo "메이플스토리 월드: PID=$mpid PRI=$pri CPU=${cpu}% MEM=$((rss / 1024))MB -> $mode_desc"
    done <<< "$msw_pids"
  else
    echo "메이플스토리 월드: 실행 중이지 않음"
  fi

  if [[ -f "$LOG_PATH" ]]; then
    echo "--- 최근 로그 ($LOG_PATH) ---"
    tail -n 10 "$LOG_PATH"
  fi
}

cmd_logs() {
  if [[ -f "$LOG_PATH" ]]; then
    tail -n 30 "$LOG_PATH"
  else
    echo "로그 파일이 아직 없습니다: $LOG_PATH"
  fi
}

cmd_uninstall() {
  cmd_stop
  rm -f "$PLIST_PATH"
  echo "LaunchAgent 제거 완료: $PLIST_PATH"
  echo "(프로젝트 폴더는 그대로 유지됩니다: $SCRIPT_DIR)"
}

case "${1:-status}" in
  start)     cmd_start ;;
  stop)      cmd_stop ;;
  restart)   cmd_restart ;;
  status)    cmd_status ;;
  logs)      cmd_logs ;;
  uninstall) cmd_uninstall ;;
  *)
    echo "사용법: $0 {start|stop|restart|status|logs|uninstall}" >&2
    exit 1
    ;;
esac
