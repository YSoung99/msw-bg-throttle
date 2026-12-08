#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat <<'EOF'
사용법
  ./uninstall.sh        서비스 등록, 로그, 빌드 파일 제거
  ./uninstall.sh --all  위 항목과 현재 클론 폴더 전체 삭제
  ./uninstall.sh --help 도움말

클론 폴더를 이미 지웠다면 터미널에서 실행하세요.
  curl -fsSL https://raw.githubusercontent.com/YSoung99/msw-bg-throttle/main/uninstall.sh | bash
EOF
}

agent_details() {
  local details
  if details="$(LC_ALL=C launchctl print "$1" 2>&1)"; then
    printf '%s\n' "$details"
  else
    case "$details" in
      *"Could not find service"*|*"Could not find domain"*) return 1 ;;
    esac
    printf '서비스 상태를 확인하지 못했습니다. 파일은 보관했습니다.\n%s\n' "$details" >&2
    return 2
  fi
}

stop_agent() {
  local service="$1"
  local details pid attempt

  if details="$(agent_details "$service")"; then
    pid="$(printf '%s\n' "$details" | awk -F'= ' '
      /^[[:space:]]*pid = [0-9]+$/ && !found { print $2; found = 1 }
    ')"
  else
    if [[ "$?" == 1 ]]; then
      echo "등록된 서비스를 찾지 못했습니다."
      return 0
    fi
    return 1
  fi

  echo "백그라운드 서비스를 종료하는 중입니다..."
  if ! launchctl bootout "$service"; then
    echo "서비스를 해제하지 못했습니다. 파일은 보관했습니다." >&2
    return 1
  fi

  for ((attempt = 0; attempt < 50; attempt++)); do
    if [[ -z "$pid" ]] || ! ps -p "$pid" >/dev/null 2>&1; then
      if agent_details "$service" >/dev/null; then
        echo "서비스가 여전히 등록되어 있습니다. 파일은 보관했습니다." >&2
        return 1
      elif [[ "$?" == 1 ]]; then
        return 0
      fi
      return 1
    fi
    sleep 0.1
  done
  echo "데몬 종료를 확인하지 못했습니다. 파일은 보관했습니다." >&2
  return 1
}

low_priority_game_pids() {
  ps -ww -axo uid=,pid=,pri=,comm= | awk -v uid="$1" '
    $1 == uid && $2 ~ /^[0-9]+$/ && $3 ~ /^[0-9]+$/ && $3 <= 10 &&
      /\/MapleStory Worlds[.]app\/Contents\/MacOS\/MapleStory Worlds$/ { print $2 }
  '
}

restore_game_priority() {
  local user_id="$1"
  local pids pid
  pids="$(low_priority_game_pids "$user_id")"
  if [[ -z "$pids" ]]; then
    return
  fi

  echo "메이플스토리 월드에 남아 있는 백그라운드 정책을 해제하는 중입니다..."
  while IFS= read -r pid; do
    if ! /usr/sbin/taskpolicy -B -p "$pid"; then
      printf 'PID %s의 정책 해제 결과를 다시 확인합니다.\n' "$pid" >&2
    fi
  done <<< "$pids"

  pids="$(low_priority_game_pids "$user_id")"
  if [[ -n "$pids" ]]; then
    echo "게임 우선순위 복원을 확인하지 못했습니다. 파일은 보관했습니다." >&2
    return 1
  fi
}

main() {
  local delete_repo=false
  case "${1:-}" in
    "") ;;
    --all) delete_repo=true ;;
    -h|--help) usage; return ;;
    *) usage >&2; return 2 ;;
  esac
  if (( $# > 1 )); then
    usage >&2
    return 2
  fi

  if [[ "$(uname -s)" != Darwin ]] || ! command -v launchctl >/dev/null; then
    echo "이 스크립트는 macOS에서 실행해 주세요." >&2
    return 1
  fi
  if [[ "${HOME:-}" != /* || ! -d "$HOME" ]]; then
    echo "사용자 홈 폴더를 확인하지 못했습니다." >&2
    return 1
  fi

  local home_dir repo_dir="" source_path="${BASH_SOURCE[0]:-}"
  home_dir="$(cd -P -- "$HOME" >/dev/null && pwd -P)"
  if [[ "$home_dir" == / ]]; then
    echo "루트 폴더를 사용자 홈으로 사용할 수 없습니다." >&2
    return 1
  fi

  if [[ -n "$source_path" && "$source_path" == "$0" && -f "$source_path" ]]; then
    repo_dir="$(cd -P -- "$(dirname -- "$source_path")" >/dev/null && pwd -P)"
  fi
  # Pipe mode has no clone path. Also protect HOME, its parents, and other directories.
  if [[ -z "$repo_dir" || "$repo_dir" == / || "$home_dir/" == "$repo_dir/"* ||
        ! -f "$repo_dir/msw_bg_throttle.swift" || ! -f "$repo_dir/control.sh" ]]; then
    repo_dir=""
  fi
  if [[ "$delete_repo" == true && -z "$repo_dir" ]]; then
    echo "--all은 소스와 control.sh가 있는 실제 클론 폴더에서 ./uninstall.sh로 실행해 주세요." >&2
    return 2
  fi

  local user_id label="com.msw-bg-throttle.agent"
  user_id="$(id -u)"
  stop_agent "gui/$user_id/$label"
  restore_game_priority "$user_id"

  echo "서비스 등록 파일과 로그를 지우는 중입니다..."
  local log_path="$home_dir/Library/Logs/msw-bg-throttle.log"
  rm -f -- "$home_dir/Library/LaunchAgents/$label.plist" "$log_path" "$log_path.1"

  if [[ "$delete_repo" == true ]]; then
    printf '클론 폴더 전체를 지우는 중입니다 (%s)\n' "$repo_dir"
    rm -rf -- "$repo_dir"
  elif [[ -n "$repo_dir" ]]; then
    rm -f -- "$repo_dir/msw-bg-throttle"
    echo "빌드 파일을 정리했습니다."
  fi

  echo "msw-bg-throttle 삭제가 완료됐습니다."
}

main "$@"
