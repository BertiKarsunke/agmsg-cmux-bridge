#!/usr/bin/env bash
set -euo pipefail

# despawn.sh — tear down a spawned crew member, the inverse of spawn.sh.
#
# Usage:
#   despawn.sh <team> <from> <name> [--force] [--timeout <secs>]
#
#   <team>   team the member is in
#   <from>   the leader's own agent name (sender of the control message)
#   <name>   the member to tear down
#
# Default (graceful): send a `ctrl:despawn` control message to <name>. The
# member's watcher (watch.sh) sees it, drops its own role (releasing the actas
# lock) and closes its own tmux pane — ending its CLI. We block until the lock
# is released, up to --timeout (default 30s); on timeout the member didn't
# respond (dead watcher, or a codex member with no Monitor) — re-run with
# --force.
#
# --force: skip the message and tear the member down from here using the
# placement recorded at spawn time — kill its tmux pane/window and drop its
# registration. For when the member's watcher can't respond.
#
# See #109. Graceful teardown's full pane-close is tmux-only (the member needs a
# tmux pane to close); an OS-terminal member drops its role but its window must
# be closed by hand.

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
SKILL_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"  # actas-lock.sh requires SKILL_DIR
# shellcheck disable=SC1091
source "$SCRIPT_DIR/lib/actas-lock.sh"
source "$SCRIPT_DIR/lib/pane.sh"

die() { echo "despawn: $*" >&2; exit 1; }

TEAM="${1:-}"; FROM="${2:-}"; NAME="${3:-}"
[ -n "$TEAM" ] && [ -n "$FROM" ] && [ -n "$NAME" ] \
  || die "Usage: despawn.sh <team> <from> <name> [--force] [--timeout <secs>]"
shift 3 || true

FORCE=0
TIMEOUT=30
while [ $# -gt 0 ]; do
  case "$1" in
    --force) FORCE=1; shift ;;
    --timeout) TIMEOUT="${2:?--timeout needs seconds}"; shift 2 ;;
    *) die "unknown option: $1" ;;
  esac
done
case "$TIMEOUT" in ''|*[!0-9]*) die "--timeout must be a whole number of seconds" ;; esac

SPAWN_REC="$(agmsg_spawn_path "$TEAM" "$NAME")"

placement_backend() {
  local id="$1"
  case "$id" in
    %*|@*) printf 'tmux\n' ;;
    *:*) printf '%s\n' "${id%%:*}" ;;
    *) printf 'unknown\n' ;;
  esac
}

placement_target() {
  local id="$1"
  case "$id" in
    %*|@*) printf '%s\n' "$id" ;;
    *:*) printf '%s\n' "${id#*:}" ;;
    *) printf '%s\n' "$id" ;;
  esac
}

kill_tmux_placement() {
  local target="$1"
  command -v tmux >/dev/null 2>&1 || return 0
  case "$target" in
    %*) tmux kill-pane   -t "$target" 2>/dev/null || true ;;
    @*) tmux kill-window -t "$target" 2>/dev/null || true ;;
  esac
}

kill_cmux_placement() {
  local target="$1"
  local -a workspace_args=()
  if [ -n "${CMUX_WORKSPACE_ID:-}" ]; then
    workspace_args=(--workspace "$CMUX_WORKSPACE_ID")
  fi
  if ! command -v cmux >/dev/null 2>&1 ||
     ! cmux close-surface --force --surface "$target" "${workspace_args[@]}" >/dev/null 2>&1; then
    echo "despawn: cmux close-surface failed for $target" >&2
  fi
}

kill_wezterm_placement() {
  local target="$1" socket="${WEZTERM_UNIX_SOCKET:-${KAKU_UNIX_SOCKET:-}}"
  command -v wezterm >/dev/null 2>&1 || return 0
  if [ -n "$socket" ]; then
    WEZTERM_UNIX_SOCKET="$socket" wezterm cli kill-pane --pane-id "$target" >/dev/null 2>&1 || true
  else
    wezterm cli kill-pane --pane-id "$target" >/dev/null 2>&1 || true
  fi
}

kill_herdr_placement() {
  local target="$1" socket="${HERDR_SOCKET_PATH:-}"
  command -v herdr >/dev/null 2>&1 || return 0
  if [ -n "$socket" ]; then
    HERDR_SOCKET_PATH="$socket" herdr pane close "$target" >/dev/null 2>&1 || true
  else
    herdr pane close "$target" >/dev/null 2>&1 || true
  fi
}

kill_recorded_placement() {
  [ -f "$SPAWN_REC" ] || return 1
  local id _proj _type
  IFS=$'\t' read -r id _proj _type < "$SPAWN_REC"
  [ -n "$id" ] || return 1
  local backend target
  backend="$(placement_backend "$id")"
  target="$(placement_target "$id")"
  case "$backend" in
    tmux) kill_tmux_placement "$target" ;;
    cmux) kill_cmux_placement "$target" ;;
    wezterm) kill_wezterm_placement "$target" ;;
    herdr) kill_herdr_placement "$target" ;;
    rex)
      local rex_bin
      if ! rex_bin="$(agmsg_pane_rex_bin)" || ! "$rex_bin" --autostart=false block close "$target" >/dev/null 2>&1; then
        echo "despawn: rex block close failed for $target" >&2
      fi
      ;;
    *) echo "despawn: unsupported placement backend '$backend' for '$id'; dropping registration only" >&2 ;;
  esac
  printf '%s\t%s\t%s' "$id" "$_proj" "$_type"   # echo back for the caller
}

if [ "$FORCE" = "1" ]; then
  [ -f "$SPAWN_REC" ] || die "no placement record for '$TEAM/$NAME' — nothing to force (was it launched via 'spawn'? graceful despawn does not need this)"
  IFS=$'\t' read -r _id _proj _type < "$SPAWN_REC"
  kill_recorded_placement >/dev/null
  # Drop the member's registration, and release its (now-stale) lock.
  if [ -n "${_proj:-}" ] && [ -n "${_type:-}" ]; then
    "$SCRIPT_DIR/reset.sh" "$_proj" "$_type" "$NAME" >/dev/null 2>&1 || true
  fi
  owner="$(actas_lock_owner "$TEAM" "$NAME")"
  [ -n "$owner" ] && actas_lock_release "$TEAM" "$NAME" "$owner" 2>/dev/null || true
  rm -f "$SPAWN_REC" 2>/dev/null || true
  echo "status=forced name=$NAME team=$TEAM"
  exit 0
fi

# --- Graceful ---
state="$(actas_lock_state "$TEAM" "$NAME" "" 2>/dev/null || echo free)"
case "$state" in
  free)
    echo "despawn: '$NAME' holds no live actas lock — nothing to confirm a teardown against (a codex member has no watcher; a tmux member may already be gone). If a window remains, use --force." >&2
    rm -f "$SPAWN_REC" 2>/dev/null || true
    echo "status=ok name=$NAME team=$TEAM note=no-live-lock"
    exit 0
    ;;
esac

"$SCRIPT_DIR/send.sh" "$TEAM" "$FROM" "$NAME" "ctrl:despawn" >/dev/null

waited=0
while true; do
  state="$(actas_lock_state "$TEAM" "$NAME" "" 2>/dev/null || echo free)"
  [ "$state" = "free" ] && break
  if [ "$waited" -ge "$TIMEOUT" ]; then
    echo "status=timeout name=$NAME team=$TEAM after=${TIMEOUT}s"
    echo "despawn: '$NAME' did not tear down within ${TIMEOUT}s — its watcher may be dead. Retry with --force." >&2
    exit 3
  fi
  sleep 1
  waited=$((waited + 1))
done

rm -f "$SPAWN_REC" 2>/dev/null || true
echo "status=ok name=$NAME team=$TEAM after=${waited}s"
