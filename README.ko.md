[English](README.md) | 한국어 | [日本語](README.ja.md)

# agmsg-cmux-bridge

[fujibee/agmsg](https://github.com/fujibee/agmsg)에 터미널 pane 연동과 planner/scout/executor 워크플로를 추가한 포크입니다.

이 포크는 메시지 전송 시 pane 알림, 터미널 자체 기능을 이용한 에이전트 실행·종료, 세션에 따른 역할 라우팅, 에이전트 3개를 시작하는 부트스트랩을 추가합니다. 기본 메시징, 전달 모드, 일반 사용법, FAQ, 스크립트 참조, 샌드박스 설정, 아키텍처, 플러그인, 빌드·확장 및 기여 방법은 [upstream README](https://github.com/fujibee/agmsg/blob/main/README.md)를 참고하세요.

## 지원 터미널

| 터미널 | Pane-push | Spawn: pane / 탭 | `despawn --force` | 이름 규칙 | 감지 / 라우팅 |
| --- | --- | --- | --- | --- | --- |
| tmux | 지원 | 기본은 분할; `--window`로 새 window 생성 | `kill-pane` / `kill-window` | 생성한 window 또는 pane = 역할 | `TMUX`, `TMUX_PANE` |
| cmux | 지원 | `--split h` 또는 `v`로 분할; 새 탭 생성은 미지원 | `close-surface` | workspace = 팀; 탭(surface) = 역할 | `CMUX_SURFACE_ID`, `CMUX_WORKSPACE_ID`; `cmux identify` |
| WezTerm / Kaku | 지원 | `--split h` 또는 `v`로 분할 | `kill-pane` | 자동 이름 변경 없음 | `WEZTERM_PANE`, `WEZTERM_UNIX_SOCKET` / `KAKU_UNIX_SOCKET` |
| herdr | 지원 | 기본은 분할; `HERDR_WORKSPACE_ID`가 있으면 `--window`로 탭 생성, 없으면 분할 | `pane close` | workspace = 팀; pane = 역할 | `HERDR_ENV=1`, `HERDR_PANE_ID`, `HERDR_SOCKET_PATH` |
| Rex | 지원 | 기본은 분할; `--window`로 새 탭 생성, 실패하면 분할로 전환 | `block close` | 탭(window) = 팀; pane(block) = 역할 | `REX_BLOCK`, 선택적으로 `AGMSG_REX_BIN` |
| 기타 OS 터미널 | 미지원 | `AGMSG_TERMINAL` / `--terminal` 템플릿으로 OS 창 생성 | 보장하지 않음 | 자동 이름 변경 없음 | OS 터미널 선택 / 템플릿 |

`--split h` / `v`는 분할 방향을 정합니다. Rex에서는 각각 `right` / `below`에 대응하며, 명시한 `--window`가 우선합니다. Rex 호출에는 `--autostart=false`를 사용하며, 생존 확인은 프로세스의 정상 동작 여부가 아닌 block의 존재 여부를 확인합니다.

cmux, herdr, Rex는 등록 시 가능한 경우 이름을 변경하며, `AGMSG_PANE_RENAME=0`으로 끌 수 있습니다. Rex는 여러 팀 역할이 탭을 공유해도 탭 이름을 변경하며 세션 이름은 유지합니다. tmux가 spawn 시 붙이는 역할 이름은 이 등록 설정과 별개입니다.

강제 종료는 `spawn`이 기록한 배치 정보를 사용합니다. 수동으로 연 에이전트에는 이 기록이 없습니다. 일반 `despawn`에는 수신 watcher가 필요하므로, watcher가 없는 Codex 세션은 `--force`가 필요할 수 있습니다.

## 포크 추가 기능

### 메시지 전송 시 pane-push

메시지를 저장한 뒤 `send.sh`가 수신자의 등록된 pane을 확인하고 inbox 확인 프롬프트를 입력합니다. pane의 생존 여부를 확인하며 여러 역할이 같은 주소를 공유하면 경고합니다. pane-push가 실패해도 저장된 메시지는 계속 확인할 수 있습니다.

`AGMSG_PANE_PUSH=0`으로 프롬프트 입력을 끌 수 있습니다. `AGMSG_PANE_COMMIT_DELAY`는 텍스트 입력과 두 번의 Enter 키 전송 사이 지연을 정합니다(기본값: `0.4`초).

역할의 pane 등록을 확인하거나 복구하려면 다음 명령을 사용하세요.

```bash
bash ~/.agents/skills/agmsg/scripts/pane.sh register <team> <role> [type] [project] [owner]
bash ~/.agents/skills/agmsg/scripts/pane.sh status <team> <role>
bash ~/.agents/skills/agmsg/scripts/pane.sh doctor <team> <role>
bash ~/.agents/skills/agmsg/scripts/pane.sh test --timeout 15 <team> <role>
bash ~/.agents/skills/agmsg/scripts/pane.sh unregister <team> <role>
```

`status`와 `doctor`는 기본적으로 현재 프로젝트와 연결된 팀을 대상으로 합니다. 모든 등록을 보려면 `--all`을 사용하세요. `test`는 에이전트가 확인용 메시지를 읽는지 검사하며 기본 제한 시간은 `15`초입니다(`AGMSG_PANE_TEST_TIMEOUT`).

### Pane 수명주기와 팀 범위

팀 가입, `actas`, 세션에 연결된 turn inbox 확인 시 역할의 현재 pane을 등록하거나 갱신합니다. 정상 종료 시 해당 세션의 pane 등록을 정리하고 다른 세션이 소유한 등록은 보존합니다. 소유자가 살아 있는 등록은 다른 소유자나 소유자 정보가 없는 호출로 덮어쓸 수 없습니다. 소유자가 종료된 등록은 교체할 수 있습니다.

`AGMSG_JOIN_REGISTER_PANE=0`은 가입 시 pane 등록을 건너뜁니다. `AGMSG_PANE_OWNER`는 소유자 토큰을 지정하며, `AGMSG_PANE_BACKEND`와 `AGMSG_PANE_SELF`는 백엔드 감지와 pane 선택을 재정의합니다.

팀은 명시한 `--team`, 유효한 세션 연결, 확인된 프로젝트 디렉터리 이름 순서로 선택합니다. 하나의 프로젝트에 여러 팀과 역할을 둘 수 있습니다. 역할을 선택하면 발신·수신·pane 갱신 범위가 해당 팀·역할 쌍으로 제한됩니다. 저장된 등록만으로는 세션의 역할을 선택하지 않습니다.

### 터미널 자체 기능을 이용한 spawn과 despawn

이 포크는 cmux, WezTerm/Kaku, herdr, Rex의 자체 pane 배치를 지원합니다. 자식 pane은 즉시 등록합니다. cmux는 새 surface를 사용할 수 있을 때까지 재시도하고, 최종 실패 시 남은 분할을 닫으며, workspace ID가 있으면 pane 크기를 균등하게 조정합니다. `AGMSG_CMUX_EQUALIZE=0`으로 크기 조정을 건너뛸 수 있습니다.

Spawn은 **기본적으로 새 세션을 시작**합니다. 역할의 이전 대화를 복원할 수 있으면 `--resume`을 사용하세요. 자식의 시작 프롬프트에는 `--team`이 포함됩니다. 실행되는 Codex는 CLI가 지원하고 확인된 전달 모드가 `monitor`가 아닐 때 `--no-daemon`을 받습니다.

예를 들어 Claude Code planner 세션에서는 다음과 같이 사용합니다.

```text
/agmsg spawn codex reviewer --team myteam
/agmsg spawn codex reviewer --team myteam --resume
/agmsg despawn reviewer --force
```

앞의 두 명령은 서로 다른 실행 방식을 보여줍니다. 터미널별 배치와 강제 종료 동작은 위 표에 있습니다. 공통 명령 문법은 [upstream 사용법](https://github.com/fujibee/agmsg/blob/main/README.md)을 참고하세요.

### 세 역할 부트스트랩과 역할 지침

`agmsg-setup.sh`는 `spawn.sh`를 통해 Claude Code `planner`, Codex `scout`, Codex `executor`를 차례로 시작합니다. 첫 spawn 실패 시 중단하고 실패한 유형·역할을 알립니다. 프로젝트 기본값은 현재 디렉터리입니다.

설치 프로그램은 [scripts/lib/role-docs-install.sh](scripts/lib/role-docs-install.sh)를 사용해 [role-docs/](role-docs/)의 관리 대상 역할 지침을 Claude와 Codex 진입점에도 추가합니다. 역할은 명시적인 역할 지정이나 팀 시작 요청이 있을 때만 활성화됩니다. 관리 블록 밖의 사용자 내용과 충돌하는 비관리 참조 파일은 보존합니다.

### 역할별 spawn 옵션

새 설치와 업데이트 시 다음 파일이 없을 때만 생성하므로 기존 설정은 보존됩니다.

| `~/.agmsg/config/` 아래 파일 | Codex 추론 수준 | 포함된 권한 옵션 |
| --- | --- | --- |
| `spawn_options.scout.yaml` | `medium` | `--dangerously-bypass-approvals-and-sandbox` |
| `spawn_options.executor.yaml` | `high` | `--dangerously-bypass-approvals-and-sandbox` |

파일을 편집해 원하는 권한을 정하세요. 역할을 개별 실행할 때 `AGMSG_SPAWN_OPTIONS_FILE`로 사용할 파일을 선택합니다.

```bash
AGMSG_SPAWN_OPTIONS_FILE="$HOME/.agmsg/config/spawn_options.scout.yaml" \
  bash ~/.agents/skills/agmsg/scripts/spawn.sh codex scout --team myteam --project "$PWD"
```

부트스트랩은 역할별로 이 파일을 자동 선택하지 않습니다. 별도 지정이 없으면 spawn은 공용 `~/.agmsg/config/spawn_options.yaml`을 읽습니다.

### 팀 상태와 알림

`team`은 구성원을 `[live]`, `[stale]`, `[unknown]`으로 표시합니다. 기본적으로 조회는 읽기 전용입니다. `AGMSG_GC_ON_LIST=1`이면 이 호스트에서 종료된 것으로 확인된 구성원도 제거합니다. 상태를 알 수 없는 구성원과 다른 호스트의 pane은 보존합니다.

신규 가입 시 `AGMSG_TEAM_LEADER`(기본값: `planner`)에게 가능한 경우 알림을 보냅니다. `AGMSG_ANNOUNCE_JOIN=0`으로 끌 수 있습니다. `AGMSG_LEAVE_ON_EXIT=1`을 설정하면 세션 정상 종료 시 프로젝트·유형 등록을 제거합니다. 비정상 종료에는 적용되지 않으며, 여러 identity로 역할이 모호하면 아무 작업도 하지 않습니다. 이 팀 가입 정보 정리는 소유자 보호를 적용한 pane 정리와 별개입니다.

## 이 포크 설치

필수 항목은 `bash`, `sqlite3`, 실행할 각 에이전트의 CLI입니다. 세 역할 부트스트랩에는 Claude Code와 Codex가 필요합니다.

```bash
git clone https://github.com/BertiKarsunke/agmsg-cmux-bridge.git
cd agmsg-cmux-bridge
bash install.sh --cmd agmsg
```

스킬 기본 위치는 `~/.agents/skills/agmsg/`입니다. 설치 후 에이전트 CLI를 다시 시작하세요. upstream npm 패키지, marketplace 설치, 이 체크아웃의 `setup.sh`는 upstream을 설치합니다. 이 포크는 체크아웃의 `install.sh`로 설치하세요.

설치된 포크를 업데이트하려면 다음을 실행하세요.

```bash
git pull
bash install.sh --update
```

## 빠른 시작: planner / scout / executor

지원 터미널에서 프로젝트 디렉터리로 이동한 뒤 실행하세요.

```bash
bash ~/.agents/skills/agmsg/scripts/agmsg-setup.sh myteam --project "$PWD"
```

지원되는 환경에서는 터미널 자체 pane에 세 역할을 실행합니다. planner의 Claude Code 세션에서 `/agmsg`로 worker에게 작업을 보내고, Codex에서는 `$agmsg`를 사용하세요. 설치된 역할 지침은 planner의 위임 흐름, scout의 압축된 MAP 보고, executor의 TASK/DONE 규약을 정의합니다. 역할을 전환할 때는 `$agmsg actas executor --team myteam`처럼 팀을 명시하세요.

다른 명령 이름으로 설치했다면 스킬 경로와 에이전트 명령의 `agmsg`를 해당 이름으로 바꾸세요.

## 포크 환경변수

| 변수 | 기본값 | 동작 |
| --- | --- | --- |
| `AGMSG_PANE_PUSH` | `1` | 전송 시 pane에 프롬프트 입력; `0`으로 비활성화합니다. |
| `AGMSG_PANE_COMMIT_DELAY` | `0.4` | 입력한 텍스트와 두 번의 Enter 키 전송 사이 지연(초). |
| `AGMSG_PANE_TEST_TIMEOUT` | `15` | 확인용 메시지 제한 시간(초); `pane.sh test --timeout`으로 재정의합니다. |
| `AGMSG_PANE_RENAME` | `1` | cmux, herdr, Rex 등록 시 가능한 경우 이름 변경; `0`으로 비활성화합니다. |
| `AGMSG_REX_BIN` | 미설정 | Rex 실행 파일 경로 재정의; 미설정 시 `PATH`, macOS 앱 번들 순서로 찾습니다. |
| `AGMSG_JOIN_REGISTER_PANE` | `1` | 가입 시 pane 등록; `0`이면 건너뜁니다. |
| `AGMSG_PANE_OWNER` | 미설정 | 명시적으로 지정하지 않았을 때 사용할 pane 등록 소유자 토큰. |
| `AGMSG_PANE_BACKEND` | 자동 감지 | pane 백엔드를 재정의합니다. |
| `AGMSG_PANE_SELF` | 자동 감지 | 현재 pane 주소를 재정의합니다. |
| `AGMSG_CMUX_EQUALIZE` | `1` | spawn 후 가능한 경우 cmux pane 크기를 균등하게 조정; `0`으로 비활성화합니다. |
| `AGMSG_SPAWN_OPTIONS_FILE` | `~/.agmsg/config/spawn_options.yaml` | 포크의 scout/executor 템플릿 등을 포함한 옵션 파일을 선택합니다. |
| `AGMSG_TEAM_LEADER` | `planner` | 가능한 경우 보낼 신규 구성원 알림의 수신자. |
| `AGMSG_ANNOUNCE_JOIN` | `1` | 가입 알림; `0`으로 비활성화합니다. |
| `AGMSG_LEAVE_ON_EXIT` | `0` | `1`이면 정상 종료 시 팀 가입 정보를 정리합니다. |
| `AGMSG_GC_ON_LIST` | `0` | `1`이면 `team` 조회 시 로컬에서 종료된 구성원을 제거합니다. |

터미널이 제공하는 변수는 지원 터미널 표에 있습니다. 공통 upstream 설정은 [upstream README](https://github.com/fujibee/agmsg/blob/main/README.md)를 참고하세요.

## Upstream 동기화

`upstream` remote가 `https://github.com/fujibee/agmsg.git`을 가리키며 작업 트리가 깨끗한 체크아웃에서 실행하세요.

```bash
bash update-upstream.sh
```

이 도구는 Git `rerere`를 켜고 `upstream`을 fetch한 뒤 `upstream/main`을 병합합니다. 작업 트리에 변경사항이 있으면 실행을 거부하며, 충돌이 발생하면 직접 해결하도록 알립니다. 충돌 처리와 병합 후 확인 절차는 [MERGE.md](MERGE.md)를 따르세요.

## 출처와 라이선스

[fujibee/agmsg](https://github.com/fujibee/agmsg)를 기반으로 합니다. pane 연동 패턴은 [paichi/cmux-bridge](https://github.com/paichi/cmux-bridge)에서 가져왔습니다. 두 프로젝트 모두 MIT 라이선스입니다.

상세 출처는 [CREDITS.md](CREDITS.md), MIT 라이선스 전문은 [LICENSE](LICENSE)를 참고하세요.
