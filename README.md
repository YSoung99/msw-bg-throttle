# msw-bg-throttle

![msw-bg-throttle](docs/hero.png)

macOS에서 메이플스토리 월드 창을 내려놓거나 다른 앱을 사용할 때 게임 본체의 스케줄링 우선순위를 낮춥니다. Apple Silicon에서는 CPU 부하와 발열을 줄이는 데 도움이 될 수 있습니다.

- macOS 기본 명령 `taskpolicy -b`로 백그라운드 우선순위를 적용하고, `-B`로 해제합니다.
- 게임이 백그라운드에 있으면 macOS 알림을 기다립니다. 게임이 활성 앱일 때만 창을 주기적으로 확인합니다.
- 사용자 로그인 시 LaunchAgent로 시작합니다. `stop`을 실행하면 데몬이 적용한 백그라운드 정책을 해제하고 종료합니다.

---

## 동작 원리

![동작 원리](docs/how-it-works.svg)

1. **다른 앱으로 전환하거나 게임 숨기기 (`Cmd + H`)**
   1초 동안 백그라운드 상태가 이어지면 `taskpolicy -b -p <PID>`를 적용합니다. 그 안에 게임으로 돌아오면 전환을 취소합니다.
2. **게임 창 최소화 (`Cmd + M`)**
   게임이 메뉴 막대에 활성 앱으로 남아 있으면 3초마다 화면에 게임 창이 있는지 확인합니다. 창이 사라지면 1초 후 다시 확인하고 절전 정책을 적용합니다. 앱 활성화 이벤트 없이 창이 복원되면 다음 창 확인 때 일반 정책을 적용합니다.
3. **게임으로 돌아가기, Space 전환, 잠자기 복귀**
   게임이 활성화되면 지연 타이머 없이 `taskpolicy -B -p <PID>`를 실행합니다. Space가 바뀌면 활성 게임 창의 표시 여부를 다시 확인하고, Mac이 잠자기에서 복귀하면 게임 상태에 맞춰 정책을 다시 적용합니다.
4. **데몬 중지**
   `./control.sh stop`으로 중지하거나 데몬이 종료 신호(`SIGTERM` / `SIGINT`)를 받으면 데몬이 낮춘 게임 본체의 우선순위를 복원합니다.

---

## 실측 효과 (Apple M4 기준)

![Apple M4 실측 비교](docs/benchmark.svg)

Apple M4 한 대에서 동일한 백그라운드 상태로 `top -stats pid,cpu,power,instrs,cycles`(2초 간격 샘플)로 측정한 예시입니다.

| 구분 | 커널 우선순위 (`PRI`) | `%CPU` (`top` 표기) | 명령어 실행량 (`INSTRS`) | CPU 클럭 수 (`CYCLES`) |
|---|---:|---:|---:|---:|
| **적용 전 (기본)** | `97` | `171.2` ~ `180.7` | 약 `456억` ~ `499억` | 약 `135억` ~ `145억` |
| **`-b` 적용 중 (절전)** | `4` | `143.0` ~ `176.3` | 약 `155억` ~ `171억` (**약 66% ↓**) | 약 `60.8억` ~ `62.4억` (**약 56% ↓**) |
| **`-B` 복구 후 (정상)** | `97` | `170.2` ~ `183.9` | 약 `434억` ~ `532억` | 약 `139억` ~ `159억` |

> `%CPU`는 코어별 사용 시간의 합계입니다. 이 측정에서 `-b` 적용 시 명령어 수가 약 66%, 사이클 수가 약 56% 줄었습니다. 실제 코어 배치와 전력 소비량(W)은 별도로 측정하지 않았습니다.

---

## 설치 방법

### 요구 사항
- **macOS** (Apple Silicon M1 이상 권장, Intel Mac에서도 우선순위/디스크 I/O 절감 동작)
- **Xcode Command Line Tools** (`swiftc` 컴파일러 포함)
  - 설치되어 있지 않다면 터미널에서 `xcode-select --install` 을 먼저 실행하세요.

### 한 번에 설치하기

```bash
git clone https://github.com/YSoung99/msw-bg-throttle.git
cd msw-bg-throttle
./install.sh
```

`install.sh` 는 다음 작업을 자동으로 처리합니다:
1. `msw_bg_throttle.swift` 를 최적화된 네이티브 바이너리로 컴파일
2. `~/Library/LaunchAgents/com.msw-bg-throttle.agent.plist` 생성 및 문법 검증(`plutil -lint`)
3. 백그라운드 서비스 등록 및 즉시 실행 (이후 사용자 로그인 시 자동 실행)

---

## 사용 및 관리 명령어

설치 폴더 안의 `control.sh` 로 언제든 상태를 확인하거나 켜고 끌 수 있습니다.

```bash
# 현재 데몬 상태, 메이플스토리 월드 우선순위(PRI), 최근 로그 확인
./control.sh status

# 데몬 중지 (데몬이 낮춘 게임 우선순위를 복원)
./control.sh stop

# 다시 시작
./control.sh start

# 재시작
./control.sh restart

# 로그 최근 30줄 보기
./control.sh logs

# 서비스 중지 및 자동 실행 등록 해제
./control.sh uninstall
```

로그는 `~/Library/Logs/msw-bg-throttle.log`에 저장합니다. 1 MiB를 넘기기 전에 현재 파일을 `msw-bg-throttle.log.1`로 옮기고 새 파일에 기록합니다. 이전 파일은 한 개만 보관합니다.

---

## 원클릭 삭제

클론 폴더에서 아래 명령 중 하나를 실행하세요.

```bash
# 서비스 중지, plist·로그·빌드 파일 삭제
./uninstall.sh

# 위 항목과 함께 클론 폴더 전체 삭제
./uninstall.sh --all
```

`--all`은 클론 폴더 안의 수정 사항과 별도로 저장한 파일도 함께 삭제합니다.

폴더를 이미 지웠다면 다음 한 줄로 남은 서비스, plist, 로그를 정리할 수 있습니다.

```bash
curl -fsSL https://raw.githubusercontent.com/YSoung99/msw-bg-throttle/main/uninstall.sh | bash
```

`./control.sh uninstall`은 데몬을 중지하고 plist만 제거합니다. 로그와 빌드 파일까지 지우려면 `./uninstall.sh`를 사용하세요.

---

## 자주 묻는 질문 (FAQ)

### Q. 어떤 프로세스에 적용하나요?

게임 본체에만 macOS의 `taskpolicy -b/-B`를 적용합니다. 넥슨 게임 보안(NGS)과 웹뷰 보조 프로세스는 대상으로 삼지 않습니다.

### Q. `status`에서 `PRI`는 무엇인가요?

`ps`가 보고한 현재 우선순위입니다. M4 측정에서 게임 본체는 절전 중 `4`, 복원 후 `97`이었습니다. 값은 실행 환경과 게임 상태에 따라 달라질 수 있습니다. 최근 로그에서 데몬의 정책 적용 결과를 함께 확인할 수 있습니다.

---

## 라이선스

[MIT License](LICENSE)
