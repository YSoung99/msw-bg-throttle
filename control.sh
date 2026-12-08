#!/usr/bin/env bash
set -euo pipefail

LABEL="com.msw-bg-throttle.agent"
DOMAIN="gui/$(id -u)"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
BIN_PATH="$SCRIPT_DIR/msw-bg-throttle"
PLIST_PATH="$HOME/Library/LaunchAgents/${LABEL}.plist"
LOG_PATH="$HOME/Library/Logs/msw-bg-throttle.log"

SERVICE="$DOMAIN/$LABEL"

agent_loaded() {
  launchctl print "$SERVICE" >/dev/null 2>&1
}

get_daemon_pid() {
  launchctl print "$SERVICE" 2>/dev/null | awk -F'= ' '
    /^[[:space:]]*pid = [0-9]+$/ && !found { print $2; found = 1 }
  ' || true
}

cmd_start() {
  if agent_loaded; then
    echo "msw-bg-throttle가 이미 등록되어 있습니다."
    cmd_status
    return
  fi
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
  launchctl bootstrap "$DOMAIN" "$PLIST_PATH"

  local pid attempt
  for ((attempt = 0; attempt < 25; attempt++)); do
    pid="$(get_daemon_pid)"
    if [[ -n "$pid" ]] && ps -p "$pid" >/dev/null 2>&1 &&
       tail -n 10 "$LOG_PATH" 2>/dev/null | grep -F "msw-bg-throttle ready (pid=$pid)" >/dev/null; then
      echo "msw-bg-throttle 시작됨"
      cmd_status
      return
    fi
    sleep 0.2
  done
  echo "오류: LaunchAgent가 등록됐지만 데몬 초기화 로그를 확인하지 못했습니다." >&2
  cmd_status
  return 1
}

cmd_stop() {
  if ! agent_loaded; then
    echo "msw-bg-throttle는 현재 등록되어 있지 않습니다."
    return
  fi

  local pid attempt
  pid="$(get_daemon_pid)"
  launchctl bootout "$SERVICE"
  for ((attempt = 0; attempt < 25; attempt++)); do
    if [[ -z "$pid" ]] || ! ps -p "$pid" >/dev/null 2>&1; then
      echo "msw-bg-throttle 중지됨"
      return
    fi
    sleep 0.2
  done
  echo "오류: 데몬 종료를 확인하지 못했습니다." >&2
  return 1
}

cmd_restart() {
  cmd_stop
  cmd_start
}

cmd_status() {
  local dpid stats msw_status
  dpid="$(get_daemon_pid)"
  stats=""
  if [[ -n "$dpid" ]]; then
    stats="$(ps -p "$dpid" -o pid=,pcpu=,rss=,state= | awk '
      { printf "PID=%s CPU=%s%% RSS=%.1fMB STATE=%s", $1, $2, $3/1024, $4 }
    ' || true)"
  fi
  if [[ -n "$stats" ]]; then
    echo "데몬 상태: 실행 중 ($stats)"
  elif agent_loaded; then
    echo "데몬 상태: 등록됨 (실행 중인 프로세스 없음)"
  else
    echo "데몬 상태: 중지됨"
  fi

  msw_status="$(ps -axo pid=,pri=,pcpu=,rss=,comm= | awk '
    /\/MapleStory Worlds[.]app\/Contents\/MacOS\/MapleStory Worlds$/ {
      mode = ($2 <= 10) ? "낮은 우선순위" : "일반 우선순위"
      printf "메이플스토리 월드: PID=%s PRI=%s CPU=%s%% RSS=%.1fMB (%s)\n", $1, $2, $3, $4/1024, mode
    }
  ')"
  if [[ -n "$msw_status" ]]; then
    printf "%s\n" "$msw_status"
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
