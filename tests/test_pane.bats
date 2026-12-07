#!/usr/bin/env bats

load test_helper

setup() {
  setup_test_env
}

teardown() {
  teardown_test_env
}

_install_fake_tmux() {
  mkdir -p "$TEST_SKILL_DIR/bin"
  {
    printf '%s\n' '#!/usr/bin/env bash'
    printf '%s\n' 'case "$1" in'
    printf '%s\n' '  list-panes) printf '"'"'%%9\n'"'"' ;;'
    printf '%s\n' '  *) exit 0 ;;'
    printf '%s\n' 'esac'
  } > "$TEST_SKILL_DIR/bin/tmux"
  chmod +x "$TEST_SKILL_DIR/bin/tmux"
  export PATH="$TEST_SKILL_DIR/bin:$PATH"
}

_install_fake_wezterm() {
  mkdir -p "$TEST_SKILL_DIR/bin"
  {
    printf '%s\n' '#!/usr/bin/env bash'
    printf '%s\n' 'if [ -n "${WEZTERM_EXPECT_SOCKET:-}" ] && [ "${WEZTERM_UNIX_SOCKET:-}" != "$WEZTERM_EXPECT_SOCKET" ]; then exit 7; fi'
    printf '%s\n' 'if [ "$1" = cli ] && [ "$2" = list ]; then printf '"'"'[{"pane_id":6}]\n'"'"'; exit 0; fi'
    printf '%s\n' 'if [ "$1" = cli ] && [ "$2" = send-text ]; then case " $* " in *" -- "*) exit 0 ;; *) cat >/dev/null || true; exit 0 ;; esac; fi'
    printf '%s\n' 'exit 0'
  } > "$TEST_SKILL_DIR/bin/wezterm"
  chmod +x "$TEST_SKILL_DIR/bin/wezterm"
  export PATH="$TEST_SKILL_DIR/bin:$PATH"
}

_install_fake_herdr() {
  mkdir -p "$TEST_SKILL_DIR/bin"
  {
    printf '%s\n' '#!/usr/bin/env bash'
    printf '%s\n' 'if [ "$1" = pane ] && [ "$2" = get ]; then [ "$3" = w1:p1 ] && exit 0 || exit 1; fi'
    printf '%s\n' 'if [ "$1" = pane ] && { [ "$2" = send-text ] || [ "$2" = send-keys ]; }; then exit 0; fi'
    printf '%s\n' 'exit 0'
  } > "$TEST_SKILL_DIR/bin/herdr"
  chmod +x "$TEST_SKILL_DIR/bin/herdr"
  export PATH="$TEST_SKILL_DIR/bin:$PATH"
}

_install_fake_rex() {
  mkdir -p "$TEST_SKILL_DIR/rex bin"
  export AGMSG_REX_BIN="$TEST_SKILL_DIR/rex bin/rex"
  cat > "$AGMSG_REX_BIN" <<'EOF'
#!/usr/bin/env bash
[ "$1" = --autostart=false ] || exit 9
shift
printf '%s\n' "$*" >> "$TEST_SKILL_DIR/rex-calls"
[ "${FAKE_REX_EXIT:-0}" = 0 ] || exit "$FAKE_REX_EXIT"
if [ "$1" = block ] && [ "$2" = inspect ]; then
  [ "$3" != block:missing ] || exit 3
  default="{\"session_id\":\"${FAKE_REX_SESSION-session:1}\",\"block\":{\"window_id\":\"${FAKE_REX_WINDOW-window:1}\"}}"
  printf '%s\n' "${FAKE_REX_INSPECT_RESPONSE-$default}"
fi
if [ "$1" = block ] && [ "$2" = ls ]; then
  [ "${FAKE_REX_LIST_EXIT:-0}" = 0 ] || exit "$FAKE_REX_LIST_EXIT"
  default='{"blocks":[{"block_id":"block:1","window_id":"window:1"}]}'
  printf '%s\n' "${FAKE_REX_BLOCKS_RESPONSE-$default}"
fi
if [ "$1" = send ]; then
  [ "$#" = 5 ] && [ "$4" = -- ] || exit 8
fi
EOF
  chmod +x "$AGMSG_REX_BIN"
}

@test "pane: rex resolves explicit binary before PATH and detects full block ID" {
  _install_fake_rex
  mkdir -p "$TEST_SKILL_DIR/bin"
  ln -s "$AGMSG_REX_BIN" "$TEST_SKILL_DIR/bin/rex"
  export PATH="$TEST_SKILL_DIR/bin:$PATH"
  run env REX_BLOCK=block:full-id bash -c '
    source "$1/lib/pane.sh"
    agmsg_pane_rex_bin
    agmsg_pane_backend
    agmsg_pane_self
  ' _ "$SCRIPTS"
  [ "$status" -eq 0 ]
  [ "$output" = "$AGMSG_REX_BIN"$'\nrex\nblock:full-id' ]

  run env -u AGMSG_REX_BIN REX_BLOCK=block:full-id bash -c '
    source "$1/lib/pane.sh"; agmsg_pane_rex_bin; agmsg_pane_backend
  ' _ "$SCRIPTS"
  [ "$status" -eq 0 ]
  [ "$output" = "$TEST_SKILL_DIR/bin/rex"$'\nrex' ]
}

@test "pane: rex needs a block and executable and honors backend and self overrides" {
  _install_fake_rex
  run bash -c 'source "$1/lib/pane.sh"; agmsg_pane_backend' _ "$SCRIPTS"
  [ "$status" -eq 0 ]
  [ "$output" != rex ]

  run env REX_BLOCK=block:1 AGMSG_REX_BIN="$TEST_SKILL_DIR/missing" bash -c '
    source "$1/lib/pane.sh"; agmsg_pane_backend
  ' _ "$SCRIPTS"
  [ "$status" -eq 0 ]
  [ "$output" != rex ]

  run env AGMSG_PANE_BACKEND=rex AGMSG_PANE_SELF=block:override bash -c '
    source "$1/lib/pane.sh"; agmsg_pane_backend; agmsg_pane_self
  ' _ "$SCRIPTS"
  [ "$status" -eq 0 ]
  [ "$output" = $'rex\nblock:override' ]

  run env REX_BLOCK=block:1 AGMSG_PANE_BACKEND=none bash -c '
    source "$1/lib/pane.sh"; agmsg_pane_backend
  ' _ "$SCRIPTS"
  [ "$status" -eq 0 ]
  [ "$output" = none ]

  run bash -c 'source "$1/lib/pane.sh"; agmsg_pane_self rex' _ "$SCRIPTS"
  [ "$status" -ne 0 ]
}

@test "pane: backend priority remains tmux then herdr then rex then cmux" {
  _install_fake_rex
  _install_fake_tmux
  _install_fake_herdr
  _install_fake_cmux_labels
  run env TMUX=session HERDR_ENV=1 HERDR_PANE_ID=w1:p1 REX_BLOCK=block:1 CMUX_SURFACE_ID=surface:1 \
    bash -c 'source "$1/lib/pane.sh"; agmsg_pane_backend' _ "$SCRIPTS"
  [ "$status" -eq 0 ]
  [ "$output" = tmux ]
  run env HERDR_ENV=1 HERDR_PANE_ID=w1:p1 REX_BLOCK=block:1 CMUX_SURFACE_ID=surface:1 \
    bash -c 'source "$1/lib/pane.sh"; agmsg_pane_backend' _ "$SCRIPTS"
  [ "$status" -eq 0 ]
  [ "$output" = herdr ]
  run env REX_BLOCK=block:1 CMUX_SURFACE_ID=surface:1 \
    bash -c 'source "$1/lib/pane.sh"; agmsg_pane_backend' _ "$SCRIPTS"
  [ "$status" -eq 0 ]
  [ "$output" = rex ]
}

@test "pane: rex inject sends literal text then two Enter presses and propagates failure" {
  _install_fake_rex
  run env AGMSG_PANE_COMMIT_DELAY=0 bash -c '
    source "$1/lib/pane.sh"; agmsg_pane_inject rex block:1 "$2"
  ' _ "$SCRIPTS" '-literal $(do not execute); `unchanged`'
  [ "$status" -eq 0 ]
  [ "$(cat "$TEST_SKILL_DIR/rex-calls")" = $'send -b block:1 -- -literal $(do not execute); `unchanged`\nsend-key -b block:1 enter\nsend-key -b block:1 enter' ]

  rm "$TEST_SKILL_DIR/rex-calls"
  run env FAKE_REX_EXIT=4 AGMSG_PANE_COMMIT_DELAY=0 bash -c '
    source "$1/lib/pane.sh"; agmsg_pane_inject rex block:1 text
  ' _ "$SCRIPTS"
  [ "$status" -ne 0 ]
  [ "$(cat "$TEST_SKILL_DIR/rex-calls")" = 'send -b block:1 -- text' ]
}

@test "pane: rex alive accepts inspect success and rejects absent blocks and connection failure" {
  _install_fake_rex
  run bash -c 'source "$1/lib/pane.sh"; agmsg_pane_alive rex block:1' _ "$SCRIPTS"
  [ "$status" -eq 0 ]
  run bash -c 'source "$1/lib/pane.sh"; agmsg_pane_alive rex block:missing' _ "$SCRIPTS"
  [ "$status" -eq 3 ]
  run env FAKE_REX_EXIT=4 bash -c 'source "$1/lib/pane.sh"; agmsg_pane_alive rex block:1' _ "$SCRIPTS"
  [ "$status" -eq 4 ]
}

@test "pane: json extraction handles multiline CRLF JSON and preserves escaped newlines" {
  run bash -c '
    source "$1/lib/pane.sh"
    agmsg_pane_json_extract "$2" "\$.session_id"
    agmsg_pane_json_extract "$2" "\$.label"
  ' _ "$SCRIPTS" $'{\r\n  "session_id": "session:1",\r\n  "label": "first\\nsecond",\r\n  "description": "it\047s a \\"quoted\\" path C:\\\\tmp"\r\n}'
  [ "$status" -eq 0 ]
  [ "$output" = $'session:1\nfirst\nsecond' ]
}

@test "pane: rex labels the block after the role and window after the team without renaming the session" {
  _install_fake_rex
  run env REX_BLOCK=block:1 bash "$SCRIPTS/pane.sh" register opus48 executor codex /tmp/x
  [ "$status" -eq 0 ]
  [ "$(cat "$TEST_SKILL_DIR/rex-calls")" = $'block rename block:1 -- executor\nblock inspect block:1 --json\nwindow rename window:1 -s session:1 -- opus48' ]
  run bash "$SCRIPTS/pane.sh" lookup opus48 executor
  [ "$status" -eq 0 ]
  [ "$output" = $'rex\tblock:1\t/tmp/x\tcodex\t' ]

  rm "$TEST_SKILL_DIR/rex-calls"
  run env REX_BLOCK=block:1 FAKE_REX_WINDOW= bash "$SCRIPTS/pane.sh" register opus48 executor codex /tmp/x
  [ "$status" -eq 0 ]
  [ "$(cat "$TEST_SKILL_DIR/rex-calls")" = $'block rename block:1 -- executor\nblock inspect block:1 --json' ]
}

@test "pane: rex labels shared windows after the team without listing their blocks" {
  _install_fake_rex
  run env REX_BLOCK=block:1 FAKE_REX_BLOCKS_RESPONSE='{"blocks":[{"block_id":"block:1","window_id":"window:1"},{"block_id":"block:other","window_id":"window:1"}]}' \
    bash "$SCRIPTS/pane.sh" register opus48 executor codex /tmp/x
  [ "$status" -eq 0 ]
  [ "$(cat "$TEST_SKILL_DIR/rex-calls")" = $'block rename block:1 -- executor\nblock inspect block:1 --json\nwindow rename window:1 -s session:1 -- opus48' ]
}

@test "pane: rex skips window naming on malformed missing or invalid session and window IDs" {
  _install_fake_rex
  local body
  for body in 'not json {{{' '{}' '{"session_id":"session:1"}' \
              '{"block":{"window_id":"window:1"}}' \
              '{"session_id":42,"block":{"window_id":"window:1"}}' \
              '{"session_id":"wrong:1","block":{"window_id":"window:1"}}' \
              '{"session_id":"session:1","block":{"window_id":42}}' \
              '{"session_id":"session:1","block":{"window_id":"wrong:1"}}'; do
    rm -f "$TEST_SKILL_DIR/rex-calls"
    run env REX_BLOCK=block:1 FAKE_REX_INSPECT_RESPONSE="$body" bash "$SCRIPTS/pane.sh" register opus48 executor codex /tmp/x
    [ "$status" -eq 0 ]
    [ "$(cat "$TEST_SKILL_DIR/rex-calls")" = $'block rename block:1 -- executor\nblock inspect block:1 --json' ]
  done
  rm "$TEST_SKILL_DIR/rex-calls"
  run env REX_BLOCK=block:1 FAKE_REX_SESSION= bash "$SCRIPTS/pane.sh" register opus48 executor codex /tmp/x
  [ "$status" -eq 0 ]
  [ "$(cat "$TEST_SKILL_DIR/rex-calls")" = $'block rename block:1 -- executor\nblock inspect block:1 --json' ]
  rm "$TEST_SKILL_DIR/rex-calls"
  run env REX_BLOCK=block:1 FAKE_REX_INSPECT_RESPONSE='{"session_id":42,"block":{"window_id":"window:1"}}' \
    bash "$SCRIPTS/pane.sh" register opus48 executor codex /tmp/x
  [ "$status" -eq 0 ]
  [ "$(cat "$TEST_SKILL_DIR/rex-calls")" = $'block rename block:1 -- executor\nblock inspect block:1 --json' ]
}

@test "pane: rex labels are optional and failures do not prevent registration" {
  _install_fake_rex
  run env REX_BLOCK=block:1 AGMSG_PANE_RENAME=0 bash "$SCRIPTS/pane.sh" register opus48 executor codex /tmp/x
  [ "$status" -eq 0 ]
  [ ! -e "$TEST_SKILL_DIR/rex-calls" ]
  run env REX_BLOCK=block:1 FAKE_REX_EXIT=4 bash "$SCRIPTS/pane.sh" register opus48 executor codex /tmp/x
  [ "$status" -eq 0 ]
  [ "$(cat "$TEST_SKILL_DIR/rex-calls")" = $'block rename block:1 -- executor\nblock inspect block:1 --json' ]
}

@test "pane: rex doctor reports binary and block hints and registry liveness" {
  _install_fake_rex
  env REX_BLOCK=block:1 bash "$SCRIPTS/pane.sh" register opus48 executor codex /tmp/x >/dev/null
  run env REX_BLOCK=block:1 bash "$SCRIPTS/pane.sh" doctor opus48 executor
  [ "$status" -eq 0 ]
  printf '%s\n' "$output" | grep -q -F -- 'detected backend: rex'
  printf '%s\n' "$output" | grep -q -F -- 'self addr: block:1'
  printf '%s\n' "$output" | grep -q -F -- "env hints: REX_BLOCK=block:1 AGMSG_REX_BIN=$AGMSG_REX_BIN"
  printf '%s\n' "$output" | grep -q -F -- 'registry opus48/executor alive: alive'
  printf '%s\n' "$output" | grep -q -F -- 'verdict: ok'
}

_install_fake_cmux_labels() {
  mkdir -p "$TEST_SKILL_DIR/bin"
  cat > "$TEST_SKILL_DIR/bin/cmux" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$TEST_SKILL_DIR/cmux-labels"
exit "${FAKE_CMUX_EXIT:-0}"
EOF
  chmod +x "$TEST_SKILL_DIR/bin/cmux"
  export PATH="$TEST_SKILL_DIR/bin:$PATH"
}

@test "pane: cmux registration labels the target surface and workspace" {
  _install_fake_cmux_labels
  run env AGMSG_PANE_BACKEND=cmux AGMSG_PANE_SELF=child-surface CMUX_WORKSPACE_ID=workspace-1 \
    bash "$SCRIPTS/pane.sh" register opus48 executor codex /tmp/x
  [ "$status" -eq 0 ]
  [ "$(cat "$TEST_SKILL_DIR/cmux-labels")" = $'rename-tab --surface child-surface -- executor\nrename-workspace --workspace workspace-1 -- opus48' ]

  rm "$TEST_SKILL_DIR/cmux-labels"
  run env -u CMUX_WORKSPACE_ID AGMSG_PANE_BACKEND=cmux AGMSG_PANE_SELF=child-surface \
    bash "$SCRIPTS/pane.sh" register opus48 executor codex /tmp/x
  [ "$status" -eq 0 ]
  [ "$(cat "$TEST_SKILL_DIR/cmux-labels")" = $'rename-tab --surface child-surface -- executor\nrename-workspace -- opus48' ]
}

@test "pane: cmux labels are optional and failures do not prevent registration" {
  _install_fake_cmux_labels
  run env AGMSG_PANE_RENAME=0 AGMSG_PANE_BACKEND=cmux AGMSG_PANE_SELF=child-surface \
    bash "$SCRIPTS/pane.sh" register opus48 executor codex /tmp/x
  [ "$status" -eq 0 ]
  [ ! -e "$TEST_SKILL_DIR/cmux-labels" ]

  run env FAKE_CMUX_EXIT=1 AGMSG_PANE_BACKEND=cmux AGMSG_PANE_SELF=child-surface \
    bash "$SCRIPTS/pane.sh" register opus48 executor codex /tmp/x
  [ "$status" -eq 0 ]
  [ "$(wc -l < "$TEST_SKILL_DIR/cmux-labels" | tr -d ' ')" = 2 ]
  run bash "$SCRIPTS/pane.sh" lookup opus48 executor
  [ "$status" -eq 0 ]
  [ "$output" = $'cmux\tchild-surface\t/tmp/x\tcodex\t' ]
}

@test "pane: herdr registration labels target pane and its workspace through the stored socket" {
  mkdir -p "$TEST_SKILL_DIR/bin"
  cat > "$TEST_SKILL_DIR/bin/herdr" <<'EOF'
#!/usr/bin/env bash
printf '%s: %s\n' "${HERDR_SOCKET_PATH:-}" "$*" >> "$TEST_SKILL_DIR/herdr-labels"
exit "${FAKE_HERDR_EXIT:-0}"
EOF
  chmod +x "$TEST_SKILL_DIR/bin/herdr"
  export PATH="$TEST_SKILL_DIR/bin:$PATH"

  run env AGMSG_PANE_BACKEND=herdr AGMSG_PANE_SELF=w1:p2 HERDR_SOCKET_PATH=/tmp/herdr.sock HERDR_WORKSPACE_ID=w9 \
    bash "$SCRIPTS/pane.sh" register opus48 executor codex /tmp/x
  [ "$status" -eq 0 ]
  [ "$(cat "$TEST_SKILL_DIR/herdr-labels")" = $'/tmp/herdr.sock: pane rename w1:p2 executor\n/tmp/herdr.sock: workspace rename w1 opus48' ]

  rm "$TEST_SKILL_DIR/herdr-labels"
  run env AGMSG_PANE_BACKEND=herdr AGMSG_PANE_SELF=unknown HERDR_SOCKET_PATH=/tmp/herdr.sock \
    bash "$SCRIPTS/pane.sh" register opus48 executor codex /tmp/x
  [ "$status" -eq 0 ]
  [ "$(cat "$TEST_SKILL_DIR/herdr-labels")" = '/tmp/herdr.sock: pane rename unknown executor' ]

  rm "$TEST_SKILL_DIR/herdr-labels"
  run env AGMSG_PANE_RENAME=0 AGMSG_PANE_BACKEND=herdr AGMSG_PANE_SELF=w1:p2 \
    bash "$SCRIPTS/pane.sh" register opus48 executor codex /tmp/x
  [ "$status" -eq 0 ]
  [ ! -e "$TEST_SKILL_DIR/herdr-labels" ]

  run env FAKE_HERDR_EXIT=1 AGMSG_PANE_BACKEND=herdr AGMSG_PANE_SELF=w1:p2 \
    bash "$SCRIPTS/pane.sh" register opus48 executor codex /tmp/x
  [ "$status" -eq 0 ]
  [ "$(wc -l < "$TEST_SKILL_DIR/herdr-labels" | tr -d ' ')" = 2 ]
  run bash "$SCRIPTS/pane.sh" lookup opus48 executor
  [ "$status" -eq 0 ]
  [[ "$output" == $'herdr\tw1:p2\t/tmp/x\tcodex\t'* ]]
}

@test "pane: registry_path uses run file under skill dir" {
  run bash -c 'source "$1/lib/pane.sh"; agmsg_pane_registry_path opus48 executor' _ "$SCRIPTS"
  [ "$status" -eq 0 ]
  [ "$output" = "$TEST_SKILL_DIR/run/pane.opus48.executor.json" ]
  [ -d "$TEST_SKILL_DIR/run" ]
}

@test "pane: registry_write and read round-trip with overrides" {
  run env AGMSG_PANE_BACKEND=tmux AGMSG_PANE_SELF=%9 bash -c 'source "$1/lib/pane.sh"; agmsg_pane_registry_write opus48 executor codex /tmp/x; agmsg_pane_registry_read opus48 executor' _ "$SCRIPTS"
  [ "$status" -eq 0 ]
  [ "$output" = $'tmux\t%9\t/tmp/x\tcodex\t' ]
}

@test "pane: registry_write stores owner and clear-if-owner guards newer registrations" {
  run env AGMSG_PANE_BACKEND=tmux AGMSG_PANE_SELF=%9 bash -c 'source "$1/lib/pane.sh"; agmsg_pane_registry_write opus48 executor codex /tmp/x owner-a; agmsg_pane_registry_owner opus48 executor' _ "$SCRIPTS"
  [ "$status" -eq 0 ]
  [ "$output" = "owner-a" ]

  run bash -c 'source "$1/lib/pane.sh"; agmsg_pane_registry_clear_if_owner opus48 executor owner-b || true; agmsg_pane_registry_read opus48 executor' _ "$SCRIPTS"
  [ "$status" -eq 0 ]
  [ "$output" = $'tmux\t%9\t/tmp/x\tcodex\t' ]

  run bash -c 'source "$1/lib/pane.sh"; agmsg_pane_registry_clear_if_owner opus48 executor owner-a; agmsg_pane_registry_read opus48 executor' _ "$SCRIPTS"
  [ "$status" -ne 0 ]
}

@test "pane: registry_write refuses to steal a live-owned registration" {
  run env AGMSG_PANE_BACKEND=tmux AGMSG_PANE_SELF=%9 bash -c 'source "$1/lib/pane.sh"
    agmsg_instance_alive() { [ "$1" = live-a ]; }
    agmsg_pane_registry_write opus48 executor codex /tmp/x live-a
    rc=0; AGMSG_PANE_SELF=%7 agmsg_pane_registry_write opus48 executor codex /tmp/x other-b 2>/dev/null || rc=$?
    [ "$rc" -eq 3 ] || exit 9
    agmsg_pane_registry_read opus48 executor' _ "$SCRIPTS"
  [ "$status" -eq 0 ]
  [ "$output" = $'tmux\t%9\t/tmp/x\tcodex\t' ]
}

@test "pane: registry_write replaces a dead-owned registration" {
  run env AGMSG_PANE_BACKEND=tmux AGMSG_PANE_SELF=%9 bash -c 'source "$1/lib/pane.sh"
    agmsg_instance_alive() { return 1; }
    agmsg_pane_registry_write opus48 executor codex /tmp/x dead-a
    AGMSG_PANE_SELF=%7 agmsg_pane_registry_write opus48 executor codex /tmp/x other-b
    agmsg_pane_registry_read opus48 executor' _ "$SCRIPTS"
  [ "$status" -eq 0 ]
  [ "$output" = $'tmux\t%7\t/tmp/x\tcodex\t' ]
}

@test "pane: cli register protects a live owner from ownerless overwrite" {
  local live_owner="live-owner.$$"
  env AGMSG_PANE_BACKEND=tmux AGMSG_PANE_SELF=%9 \
    bash "$SCRIPTS/pane.sh" register opus48 executor codex /tmp/x "$live_owner" >/dev/null

  run env AGMSG_PANE_BACKEND=tmux AGMSG_PANE_SELF=%8 \
    bash "$SCRIPTS/pane.sh" register opus48 executor codex /tmp/x "$live_owner"
  [ "$status" -eq 0 ]

  run env AGMSG_PANE_BACKEND=tmux AGMSG_PANE_SELF=%7 \
    bash "$SCRIPTS/pane.sh" register opus48 executor codex /tmp/x
  [ "$status" -eq 1 ]
  [[ "$output" == *"owned by live session $live_owner; not overwriting"* ]]

  run bash "$SCRIPTS/pane.sh" lookup opus48 executor
  [ "$status" -eq 0 ]
  [ "$output" = $'tmux\t%8\t/tmp/x\tcodex\t' ]
}

@test "pane: cli register replaces a dead owner with ownerless write" {
  env AGMSG_PANE_BACKEND=tmux AGMSG_PANE_SELF=%9 \
    bash "$SCRIPTS/pane.sh" register opus48 executor codex /tmp/x dead-owner.99999999 >/dev/null

  run env AGMSG_PANE_BACKEND=tmux AGMSG_PANE_SELF=%7 \
    bash "$SCRIPTS/pane.sh" register opus48 executor codex /tmp/x
  [ "$status" -eq 0 ]

  run bash "$SCRIPTS/pane.sh" lookup opus48 executor
  [ "$status" -eq 0 ]
  [ "$output" = $'tmux\t%7\t/tmp/x\tcodex\t' ]
}

@test "pane: clear-if-owner removes legacy ownerless registrations" {
  AGMSG_PANE_BACKEND=tmux AGMSG_PANE_SELF=%9 bash -c 'source "$1/lib/pane.sh"; agmsg_pane_registry_write opus48 executor codex /tmp/x' _ "$SCRIPTS"

  run bash -c 'source "$1/lib/pane.sh"; agmsg_pane_registry_clear_if_owner opus48 executor owner-a; agmsg_pane_registry_read opus48 executor' _ "$SCRIPTS"
  [ "$status" -ne 0 ]
}

@test "pane: registry_write stores wezterm socket" {
  run env AGMSG_PANE_BACKEND=wezterm AGMSG_PANE_SELF=6 KAKU_UNIX_SOCKET=/tmp/kaku.sock bash -c 'source "$1/lib/pane.sh"; agmsg_pane_registry_write opus48 executor codex /tmp/x; agmsg_pane_registry_read opus48 executor' _ "$SCRIPTS"
  [ "$status" -eq 0 ]
  [ "$output" = $'wezterm\t6\t/tmp/x\tcodex\t/tmp/kaku.sock' ]
}

@test "pane: herdr backend detects self, stores socket, and checks liveness" {
  _install_fake_herdr
  run env HERDR_ENV=1 HERDR_PANE_ID=w1:p1 HERDR_SOCKET_PATH=/tmp/herdr.sock \
    bash -c 'source "$1/lib/pane.sh"; printf "%s\n" "$(agmsg_pane_backend)" "$(agmsg_pane_self herdr)"; agmsg_pane_registry_write opus48 executor codex /tmp/x; agmsg_pane_registry_read opus48 executor; agmsg_pane_alive herdr w1:p1 "$(agmsg_pane_socket herdr)"' _ "$SCRIPTS"
  [ "$status" -eq 0 ]
  [[ "$output" == *$'herdr\nw1:p1'* ]]
  [[ "$output" == *$'herdr\tw1:p1\t/tmp/x\tcodex\t/tmp/herdr.sock'* ]]
}

@test "pane: cli lookup prints machine-readable registration" {
  AGMSG_PANE_BACKEND=tmux AGMSG_PANE_SELF=%9 bash "$SCRIPTS/pane.sh" register opus48 executor codex /tmp/x >/dev/null

  run bash "$SCRIPTS/pane.sh" lookup opus48 executor
  [ "$status" -eq 0 ]
  [ "$output" = $'tmux\t%9\t/tmp/x\tcodex\t' ]
}

@test "pane: status defaults to current project teams and --all keeps global view" {
  local project_a="$BATS_TEST_TMPDIR/project-a"
  local project_b="$BATS_TEST_TMPDIR/project-b"
  mkdir -p "$project_a" "$project_b"
  AGMSG_ANNOUNCE_JOIN=0 bash "$SCRIPTS/join.sh" opus48 executor codex "$project_a" >/dev/null
  AGMSG_ANNOUNCE_JOIN=0 bash "$SCRIPTS/join.sh" my1pick scout codex "$project_b" >/dev/null
  AGMSG_PANE_BACKEND=tmux AGMSG_PANE_SELF=%9 bash "$SCRIPTS/pane.sh" register opus48 executor codex "$project_a" >/dev/null
  AGMSG_PANE_BACKEND=tmux AGMSG_PANE_SELF=%10 bash "$SCRIPTS/pane.sh" register my1pick scout codex "$project_b" >/dev/null

  run env PROJECT="$project_a" SCRIPTS="$SCRIPTS" bash -c 'cd "$PROJECT" && bash "$SCRIPTS/pane.sh" status'
  [ "$status" -eq 0 ]
  [[ "$output" == *$'opus48\texecutor'* ]]
  [[ "$output" != *"my1pick"* ]]

  run env PROJECT="$project_a" SCRIPTS="$SCRIPTS" bash -c 'cd "$PROJECT" && bash "$SCRIPTS/pane.sh" status --all'
  [ "$status" -eq 0 ]
  [[ "$output" == *$'opus48\texecutor'* ]]
  [[ "$output" == *$'my1pick\tscout'* ]]
}

@test "pane: doctor defaults to current project teams and --all keeps global collision checks" {
  _install_fake_tmux
  local project_a="$BATS_TEST_TMPDIR/project-a"
  local project_b="$BATS_TEST_TMPDIR/project-b"
  mkdir -p "$project_a" "$project_b"
  AGMSG_ANNOUNCE_JOIN=0 bash "$SCRIPTS/join.sh" opus48 executor codex "$project_a" >/dev/null
  AGMSG_ANNOUNCE_JOIN=0 bash "$SCRIPTS/join.sh" my1pick scout codex "$project_b" >/dev/null
  AGMSG_PANE_BACKEND=tmux AGMSG_PANE_SELF=%9 bash "$SCRIPTS/pane.sh" register opus48 executor codex "$project_a" >/dev/null
  AGMSG_PANE_BACKEND=tmux AGMSG_PANE_SELF=%9 bash "$SCRIPTS/pane.sh" register my1pick scout codex "$project_b" >/dev/null

  run env PROJECT="$project_a" SCRIPTS="$SCRIPTS" AGMSG_PANE_BACKEND=tmux AGMSG_PANE_SELF=%9 TMUX=tmux-session TMUX_PANE=%9 bash -c 'cd "$PROJECT" && bash "$SCRIPTS/pane.sh" doctor'
  [ "$status" -eq 0 ]
  [[ "$output" =~ "registry opus48/executor: present" ]]
  [[ "$output" != *"my1pick"* ]]
  [[ "$output" != *"COLLISION"* ]]
  [[ "$output" =~ "verdict: ok" ]]

  run env PROJECT="$project_a" SCRIPTS="$SCRIPTS" AGMSG_PANE_BACKEND=tmux AGMSG_PANE_SELF=%9 TMUX=tmux-session TMUX_PANE=%9 bash -c 'cd "$PROJECT" && bash "$SCRIPTS/pane.sh" doctor --all'
  [ "$status" -eq 0 ]
  [[ "$output" =~ "registry opus48/executor: present" ]]
  [[ "$output" =~ "registry my1pick/scout: present" ]]
  [[ "$output" =~ "COLLISION" ]]
  [[ "$output" =~ "verdict: collision (duplicate pane addr:" ]]
}

@test "pane: cli unregister clears registration" {
  AGMSG_PANE_BACKEND=tmux AGMSG_PANE_SELF=%9 bash "$SCRIPTS/pane.sh" register opus48 executor codex /tmp/x >/dev/null

  run bash "$SCRIPTS/pane.sh" unregister opus48 executor
  [ "$status" -eq 0 ]

  run bash "$SCRIPTS/pane.sh" lookup opus48 executor
  [ "$status" -ne 0 ]
}

@test "pane: test reports responsive when ping is consumed" {
  _install_fake_tmux
  AGMSG_PANE_BACKEND=tmux AGMSG_PANE_SELF=%9 bash "$SCRIPTS/pane.sh" register opus48 executor codex /tmp/x owner-a >/dev/null

  (
    for _ in {1..30}; do
      out="$(bash "$SCRIPTS/inbox.sh" opus48 executor --quiet 2>/dev/null || true)"
      case "$out" in
        *"ctrl:ping "*) exit 0 ;;
      esac
      sleep 0.1
    done
    exit 1
  ) &
  local consumer=$!

  run env AGMSG_PANE_COMMIT_DELAY=0 bash "$SCRIPTS/pane.sh" test --timeout 5 opus48 executor
  wait "$consumer" || true
  [ "$status" -eq 0 ]
  [[ "$output" =~ "status=responsive" ]]
}

@test "pane: test reports unresponsive without consuming ping" {
  _install_fake_tmux
  AGMSG_PANE_BACKEND=tmux AGMSG_PANE_SELF=%9 bash "$SCRIPTS/pane.sh" register opus48 executor codex /tmp/x owner-a >/dev/null

  run env AGMSG_PANE_COMMIT_DELAY=0 bash "$SCRIPTS/pane.sh" test --timeout 0 opus48 executor
  [ "$status" -eq 0 ]
  [[ "$output" =~ "status=unresponsive" ]]
  [[ "$output" =~ "reason=ping-timeout" ]]
}

@test "pane: test scans the full unread backlog before deciding the ping was consumed" {
  _install_fake_tmux
  AGMSG_PANE_BACKEND=tmux AGMSG_PANE_SELF=%9 bash "$SCRIPTS/pane.sh" register opus48 executor codex /tmp/x owner-a >/dev/null

  SKILL_DIR="$TEST_SKILL_DIR" bash -c '
    source "$1/lib/storage.sh"
    agmsg_storage_load
    i=0
    while [ "$i" -lt 130 ]; do
      storage_send opus48 sender executor "backlog-$i" >/dev/null
      i=$((i + 1))
    done
  ' _ "$SCRIPTS"

  run env AGMSG_PANE_COMMIT_DELAY=0 bash "$SCRIPTS/pane.sh" test --timeout 0 opus48 executor
  [ "$status" -eq 0 ]
  [[ "$output" =~ "status=unresponsive" ]]
  [[ "$output" =~ "reason=ping-timeout" ]]
}

@test "pane: test uses the selected JSONL storage driver" {
  _install_fake_tmux
  AGMSG_PANE_BACKEND=tmux AGMSG_PANE_SELF=%9 bash "$SCRIPTS/pane.sh" register opus48 executor codex /tmp/x owner-a >/dev/null

  run env AGMSG_STORAGE_DRIVER=jsonl AGMSG_PANE_COMMIT_DELAY=0 \
    bash "$SCRIPTS/pane.sh" test --timeout 0 opus48 executor
  [ "$status" -eq 0 ]
  [[ "$output" =~ "status=unresponsive" ]]
  [[ "$output" =~ "reason=ping-timeout" ]]
  run env AGMSG_STORAGE_DRIVER=jsonl SKILL_DIR="$TEST_SKILL_DIR" bash -c '
    source "$1/lib/storage.sh"
    agmsg_storage_load
    storage_store_exists opus48
  ' _ "$SCRIPTS"
  [ "$status" -eq 0 ]
}

@test "pane: test reports a probe error when the storage driver cannot load" {
  _install_fake_tmux
  AGMSG_PANE_BACKEND=tmux AGMSG_PANE_SELF=%9 bash "$SCRIPTS/pane.sh" register opus48 executor codex /tmp/x owner-a >/dev/null

  run env AGMSG_STORAGE_DRIVER=does-not-exist AGMSG_PANE_COMMIT_DELAY=0 \
    bash "$SCRIPTS/pane.sh" test --timeout 0 opus48 executor
  [ "$status" -ne 0 ]
  [[ "$output" =~ "status=error" ]]
  [[ "$output" =~ "reason=probe-storage-load" ]]
  [[ "$output" != *"status=responsive"* ]]
}

@test "pane: test reports unresponsive when registered pane is gone" {
  _install_fake_tmux
  AGMSG_PANE_BACKEND=tmux AGMSG_PANE_SELF=%10 bash "$SCRIPTS/pane.sh" register opus48 executor codex /tmp/x owner-a >/dev/null

  run bash "$SCRIPTS/pane.sh" test --timeout 0 opus48 executor
  [ "$status" -eq 0 ]
  [[ "$output" =~ "status=unresponsive" ]]
  [[ "$output" =~ "reason=pane-not-alive" ]]
}

@test "pane: doctor exits zero and reports missing backend" {
  run env AGMSG_PANE_BACKEND=none bash "$SCRIPTS/pane.sh" doctor
  [ "$status" -eq 0 ]
  [[ "$output" =~ "detected backend: none" ]]
  [[ "$output" =~ "self addr: (none)" ]]
  [[ "$output" =~ "env hints: (none)" ]]
  [[ "$output" =~ "registry: none" ]]
  [[ "$output" =~ "verdict: no pane backend detected" ]]
}

@test "pane: doctor reports injected backend self and env hints without cmux" {
  run env AGMSG_PANE_BACKEND=cmux AGMSG_PANE_SELF=surface:42 CMUX_SURFACE_ID=surface:42 bash "$SCRIPTS/pane.sh" doctor
  [ "$status" -eq 0 ]
  [[ "$output" =~ "detected backend: cmux" ]]
  [[ "$output" =~ "self addr: surface:42" ]]
  [[ "$output" =~ "env hints: CMUX_SURFACE_ID=surface:42" ]]
  [[ "$output" =~ "registry: none" ]]
  [[ "$output" =~ "verdict: no pane registered" ]]
}

@test "pane: doctor reports specific registry and alive state" {
  _install_fake_tmux
  AGMSG_PANE_BACKEND=tmux AGMSG_PANE_SELF=%9 bash "$SCRIPTS/pane.sh" register opus48 executor codex /tmp/x >/dev/null

  run env AGMSG_PANE_BACKEND=tmux AGMSG_PANE_SELF=%9 TMUX=tmux-session TMUX_PANE=%9 bash "$SCRIPTS/pane.sh" doctor opus48 executor
  [ "$status" -eq 0 ]
  [[ "$output" =~ "detected backend: tmux" ]]
  [[ "$output" =~ "self addr: %9" ]]
  [[ "$output" =~ "env hints: TMUX=tmux-session TMUX_PANE=%9" ]]
  [[ "$output" =~ "registry opus48/executor: present" ]]
  [[ "$output" =~ "registry opus48/executor backend: tmux" ]]
  [[ "$output" =~ "registry opus48/executor addr: %9" ]]
  [[ "$output" =~ "registry opus48/executor project: /tmp/x" ]]
  [[ "$output" =~ "registry opus48/executor alive: alive" ]]
  [[ "$output" =~ "verdict: ok" ]]
}

@test "pane: doctor flags two members sharing one addr as a collision" {
  # Two workers registered to the same cmux surface — the pane-push collision
  # from BUG-spawn-shared-pane-collision. doctor must not report "ok".
  AGMSG_PANE_BACKEND=cmux AGMSG_PANE_SELF=surface:11 bash "$SCRIPTS/pane.sh" register my1pick scout codex /tmp/x >/dev/null
  AGMSG_PANE_BACKEND=cmux AGMSG_PANE_SELF=surface:11 bash "$SCRIPTS/pane.sh" register my1pick executor codex /tmp/x >/dev/null

  run env AGMSG_PANE_BACKEND=cmux AGMSG_PANE_SELF=surface:11 CMUX_SURFACE_ID=surface:11 bash "$SCRIPTS/pane.sh" doctor --all
  [ "$status" -eq 0 ]
  [[ "$output" =~ "COLLISION" ]]
  [[ "$output" =~ "verdict: collision (duplicate pane addr:" ]]
}

@test "pane: doctor reports missing specific registry" {
  run env AGMSG_PANE_BACKEND=wezterm AGMSG_PANE_SELF=6 bash "$SCRIPTS/pane.sh" doctor opus48 executor
  [ "$status" -eq 0 ]
  [[ "$output" =~ "detected backend: wezterm" ]]
  [[ "$output" =~ "self addr: 6" ]]
  [[ "$output" =~ "registry opus48/executor: missing" ]]
  [[ "$output" =~ "verdict: no pane registered" ]]
}

@test "pane: doctor and test use stored wezterm socket" {
  _install_fake_wezterm
  AGMSG_PANE_BACKEND=wezterm AGMSG_PANE_SELF=6 KAKU_UNIX_SOCKET=/tmp/kaku.sock bash "$SCRIPTS/pane.sh" register opus48 executor codex /tmp/x >/dev/null

  run env AGMSG_PANE_BACKEND=wezterm AGMSG_PANE_SELF=6 WEZTERM_PANE=6 KAKU_UNIX_SOCKET=/tmp/kaku.sock WEZTERM_EXPECT_SOCKET=/tmp/kaku.sock bash "$SCRIPTS/pane.sh" doctor opus48 executor
  [ "$status" -eq 0 ]
  [[ "$output" =~ "detected backend: wezterm" ]]
  [[ "$output" =~ "self addr: 6" ]]
  [[ "$output" =~ "env hints: WEZTERM_PANE=6 KAKU_UNIX_SOCKET=/tmp/kaku.sock" ]]
  [[ "$output" =~ "registry opus48/executor: present" ]]
  [[ "$output" =~ "registry opus48/executor backend: wezterm" ]]
  [[ "$output" =~ "registry opus48/executor addr: 6" ]]
  [[ "$output" =~ "registry opus48/executor project: /tmp/x" ]]
  [[ "$output" =~ "registry opus48/executor alive: alive" ]]
  [[ "$output" =~ "verdict: ok" ]]

  run env AGMSG_PANE_TEST_TIMEOUT=0 AGMSG_PANE_COMMIT_DELAY=0 WEZTERM_EXPECT_SOCKET=/tmp/kaku.sock bash "$SCRIPTS/pane.sh" test opus48 executor
  [ "$status" -eq 0 ]
  [[ "$output" =~ "status=unresponsive" ]]
}
