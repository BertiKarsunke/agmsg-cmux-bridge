#!/usr/bin/env bash
set -euo pipefail

# spawn.sh — launch a NEW agent process and have it take an actas identity.
#
# Given an agent-type and an actas <name>, spawn.sh:
#   1. pre-joins <name> to a team for the target project (so the child's
#      actas flow just claims the role instead of prompting for a team),
#   2. opens a place to run it — a tmux pane/window when run inside tmux,
#      otherwise an OS terminal window,
#   3. launches the agent CLI there with the agent-type's agmsg invocation
#      prefix plus `agmsg actas <name>` as its initial prompt, so the new
#      agent comes up already registered and addressable.
#
# Usage:
#   spawn.sh <agent-type> <name> [options]
#   spawn.sh <agent-type> <name> --boot-prompt "<initial task>" [options]
#
#   <agent-type>   any registered type whose manifest is spawnable: a `cli=`
#                  binary (direct-CLI launch) or a `spawn=` node launcher
#   <name>         actas identity for the spawned agent
#
# Options:
#   --boot-prompt <text>    an initial task for the spawned agent. When given, the
#                      boot prompt becomes the actas slash command followed
#                      (newline-separated) by <text>, so the new agent claims
#                      its identity AND acts on the task in its first turn —
#                      handy for a codex peer (no Monitor), where a message
#                      sent after spawn would never reach the idle session.
#                      An empty string (`--boot-prompt ""`) means no task.
#   --project <path>   project to launch in (default: $PWD)
#   --team <team>      team to join <name> into (default: auto-resolved from
#                      the project's existing registrations; required when the
#                      project belongs to more than one team)
#   --window           open a new tmux WINDOW instead of splitting the pane
#                      (only meaningful inside tmux)
#   --split h|v        tmux split direction when splitting the current window
#                      (h = left/right [default], v = top/bottom)
#   --terminal <tmpl>  terminal command template for the non-tmux path; a
#                      `{cmd}` placeholder is replaced with the path to the
#                      generated boot script (an executable file the terminal
#                      should run). Overrides $AGMSG_TERMINAL and config
#                      `spawn.terminal`.
#   --no-wait          don't block on the readiness handshake; return as soon
#                      as the agent is launched (fire-and-forget)
#   --ready-timeout N  seconds to wait for readiness before giving up
#                      (default 90; on timeout, prints status=timeout, exit 3)
#   --model <id>       launch the agent on a specific model. The id is passed
#                      through to the CLI unchecked (the CLI rejects unknown
#                      ids); the flag spelling comes from the type's manifest
#                      `model_arg=`. Refused for a type with no model_arg.
#   --resume           bring the role back into its last session's context
#                      when the type supports resume (manifest `resume_arg=`)
#                      and that transcript still exists (#339). Without it,
#                      spawn always boots a brand-new session.
#   --fresh            accepted for compatibility; fresh is the default.
#
# Spawn options: extra CLI args to always pass a given type's launched
# binary (e.g. a default permission mode or sandbox policy), configured
# per-type in a YAML file rather than hardcoded — see
# scripts/lib/spawn-options.sh. File: $AGMSG_SPAWN_OPTIONS_FILE, else
# ~/.agmsg/config/spawn_options.yaml. Optional; a missing file/section is a
# no-op.
#
# Readiness: by default spawn blocks until the new agent's watcher attaches and
# is receiving (it prints `status=ready ...`), so a leader can safely send work
# right after spawn returns without racing the agent's cold start. Codex has no
# Monitor, so the wait is skipped for codex.
#
# Scope note: spawnable types are those whose manifest declares `spawnable=yes`;
# macOS is the primary target, Linux and
# Windows are best-effort (no guarantee — please open an issue/PR if a given
# terminal does not work). Headless environments (no tmux and no usable
# terminal) error out, because the agent CLIs need an interactive terminal.

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
SKILL_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"  # actas-lock.sh requires SKILL_DIR
TEAMS_DIR="$SKILL_DIR/teams"
# shellcheck disable=SC1091
source "$SCRIPT_DIR/lib/actas-lock.sh"
# shellcheck disable=SC1091
source "$SCRIPT_DIR/lib/type-registry.sh"
# shellcheck disable=SC1091
source "$SCRIPT_DIR/lib/storage.sh"
# shellcheck disable=SC1091
source "$SCRIPT_DIR/lib/spawn-options.sh"
# shellcheck disable=SC1091
source "$SCRIPT_DIR/lib/resolve-project.sh"
# shellcheck disable=SC1091
source "$SCRIPT_DIR/lib/role-session.sh"  # role->session record lookup (#339)
# shellcheck disable=SC1091
source "$SCRIPT_DIR/lib/boot-command.sh"  # shared boot-command construction (#339)
# shellcheck disable=SC1091
source "$SCRIPT_DIR/lib/pane.sh"

die() { echo "spawn: $*" >&2; exit 1; }

# --- Parse positional args ---
AGENT_TYPE="${1:-}"
NAME="${2:-}"
[ -n "$AGENT_TYPE" ] || die "Usage: spawn.sh <agent-type> <name> [options]"
[ -n "$NAME" ] || die "Usage: spawn.sh <agent-type> <name> [options]"
shift 2 || true

# A type is spawnable iff its manifest declares `spawnable=yes` (direct-CLI) OR a
# `spawn=` node launcher. The error lists the computed spawnable set from the
# registry — no type name is hardcoded here.
spawnable_types() {
  local t
  while IFS= read -r t; do
    [ -n "$t" ] || continue
    # `if` (not `&& printf`) so a non-spawnable last type does not leave the loop
    # — and thus the function — with a non-zero status, which `set -e`+pipefail
    # would turn into a silent exit at the `SUPPORTED_LIST=$(...)` assignment.
    if [ "$(agmsg_type_get "$t" spawnable)" = "yes" ] || [ -n "$(agmsg_type_get "$t" spawn)" ]; then
      printf '%s\n' "$t"
    fi
  done <<EOF
$(agmsg_known_types | sort -u)
EOF
  return 0
}
SUPPORTED_LIST="$(spawnable_types | paste -sd, - | sed 's/,/, /g')"
if ! agmsg_is_known_type "$AGENT_TYPE"; then
  die "unknown agent type '$AGENT_TYPE' (supported: ${SUPPORTED_LIST})"
elif [ "$(agmsg_type_get "$AGENT_TYPE" spawnable)" != "yes" ] && [ -z "$(agmsg_type_get "$AGENT_TYPE" spawn)" ]; then
  # Gate must match spawnable_types(): spawnable iff `spawnable=yes` OR a `spawn=`
  # node launcher. (Honouring only spawnable=yes here would reject a node-launcher
  # add-on while still listing it in SUPPORTED_LIST.)
  die "agent type '$AGENT_TYPE' is not supported by spawn yet (supported: ${SUPPORTED_LIST})"
fi

# --- Parse options ---
PROJECT="$PWD"
PROMPT=""            # --boot-prompt: optional initial task appended to the actas prompt
                     # (empty string = no task, so the `[ -n "$PROMPT" ]` guard
                     #  below leaves the boot prompt unchanged)
TEAM=""
TMUX_TARGET="pane"   # pane | window
SPLIT="h"            # h | v
TERMINAL_TMPL=""     # --terminal override (resolved below if empty)
WAIT_READY=1         # block until the spawned agent's watcher attaches
READY_TIMEOUT=90     # seconds to wait for readiness before giving up
MODEL_ID=""          # --model: pass-through model id for the launched CLI
FRESH=1              # default fresh; --resume opts into the role's prior session

while [ $# -gt 0 ]; do
  case "$1" in
    # `${2?...}` (not `:?`) errors only when the arg is MISSING; an explicit
    # empty string (`--boot-prompt ""`) is allowed through and treated as "no task"
    # by the `[ -n "$PROMPT" ]` guard, so a scripted `--boot-prompt "$VAR"` with an
    # empty VAR degrades to a plain spawn instead of aborting.
    --boot-prompt)  PROMPT="${2?--boot-prompt needs a task}"; shift 2 ;;
    --project) PROJECT="${2:?--project needs a path}"; shift 2 ;;
    --team)    TEAM="${2:?--team needs a name}"; shift 2 ;;
    --window)  TMUX_TARGET="window"; shift ;;
    --split)   SPLIT="${2:?--split needs h|v}"; shift 2 ;;
    --terminal) TERMINAL_TMPL="${2:?--terminal needs a template}"; shift 2 ;;
    --no-wait) WAIT_READY=0; shift ;;
    --ready-timeout) READY_TIMEOUT="${2:?--ready-timeout needs seconds}"; shift 2 ;;
    --model) MODEL_ID="${2:?--model needs a model id}"; shift 2 ;;
    --fresh) FRESH=1; shift ;;
    --resume) FRESH=0; shift ;;
    *) die "unknown option: $1" ;;
  esac
done

case "$SPLIT" in h|v) ;; *) die "--split must be 'h' or 'v'" ;; esac
case "$READY_TIMEOUT" in ''|*[!0-9]*) die "--ready-timeout must be a whole number of seconds" ;; esac

# Resolve the terminal override for the non-tmux path:
#   --terminal  >  $AGMSG_TERMINAL  >  config spawn.terminal
# A value containing a `{cmd}` placeholder is treated as a command template
# on every platform. A bare value (no placeholder) is honored only on macOS,
# as an app-name hint (e.g. "iterm"); on Linux/Windows a bare value is an
# error, since those paths need an explicit template to know how to invoke it.
if [ -z "$TERMINAL_TMPL" ]; then
  TERMINAL_TMPL="${AGMSG_TERMINAL:-}"
fi
if [ -z "$TERMINAL_TMPL" ]; then
  TERMINAL_TMPL="$("$SCRIPT_DIR/config.sh" get spawn.terminal "" 2>/dev/null || true)"
fi

is_terminal_template() { [[ "$1" == *"{cmd}"* ]]; }

# Normalize the project path so registrations/lookups are consistent with the
# rest of agmsg (which keys on the path as given by the caller's pwd).
if [ ! -d "$PROJECT" ]; then
  die "project path does not exist: $PROJECT"
fi
PROJECT="$(cd "$PROJECT" && pwd)"
PROJECT="$(agmsg_normalize_project_path "$PROJECT")"

# --- Resolve the launch method from the manifest ---
# A non-empty `spawn=` launcher means this type runs via a Node launcher (e.g. an
# external add-on); otherwise it is a direct-CLI launch. The `cli=` binary is
# REQUIRED for direct-CLI types and OPTIONAL for node launchers (which resolve
# their own runtime). No per-type case — all data-driven from the manifest.
#
# `cli=` is trusted manifest data (agmsg ships it, not runtime user input), so
# it may be a single binary name OR a fixed command-line prefix of several
# space-separated tokens — a subcommand and/or fixed flags a CLI needs before
# its own options (e.g. `opencode run --interactive`, whose message is not a
# top-level argument). Only the first word names the actual executable to
# resolve/check; the rest are passed through as-is in the boot script below.
SPAWN_LAUNCHER="$(agmsg_type_get "$AGENT_TYPE" spawn)"
CLI_BIN="$(agmsg_type_get "$AGENT_TYPE" cli)"
CLI_BIN_EXE="${CLI_BIN%% *}"
CLI_PATH=""
if [ -n "$CLI_BIN" ]; then
  command -v "$CLI_BIN_EXE" >/dev/null 2>&1 \
    || die "'$CLI_BIN_EXE' not found on PATH — install the ${AGENT_TYPE} CLI first"
  CLI_PATH="$(command -v "$CLI_BIN_EXE")"
elif [ -z "$SPAWN_LAUNCHER" ]; then
  die "agent type '$AGENT_TYPE' manifest declares neither a 'cli' binary nor a 'spawn' launcher"
fi

# --model is pass-through: the model id is handed to the CLI unchecked (the CLI
# rejects an unknown id), so agmsg never has to track each vendor's model list.
# The flag SPELLING differs per CLI, so it comes from the manifest `model_arg=`
# (e.g. claude-code/grok-build use --model, codex uses -m). A type with no
# model_arg has no known flag, so --model is refused rather than guessed.
MODEL_ARG="$(agmsg_type_get "$AGENT_TYPE" model_arg)"
if [ -n "$MODEL_ID" ] && [ -z "$MODEL_ARG" ]; then
  die "agent type '$AGENT_TYPE' does not support --model (no model_arg in its manifest)"
fi

# Note: prompt_arg= (some CLIs require the actas prompt as a named flag's value
# rather than a bare positional, e.g. antigravity's --prompt-interactive) is
# resolved inside agmsg_role_cli_args (lib/boot-command.sh) now, so it stays in
# sync with the name/resume flags across spawn and resurrect-panes.sh.

# Session display name (#339). A type whose manifest declares `name_arg=` (e.g.
# claude-code's -n) is launched with `<name_arg> <team>-<agent>`, so the spawned
# session is born named after its role: meaningful in the prompt box / resume
# picker, and -- key for the tmux-resurrect hook -- recorded verbatim in the
# argv resurrect saves. Types without the key skip naming (unchanged). The name
# joins team and agent with a '-'; either half may itself contain '-', so the
# role-session record stores the whole `name=` for reverse lookup rather than
# splitting it apart.
# SESSION_NAME (<team>-<agent>) and the resume-or-fresh decision (#339) are both
# computed AFTER team resolution below (a project-resolved --team is only known
# then). The role-identity CLI args (name_arg/resume_arg/prompt) are emitted by
# agmsg_role_cli_args (lib/boot-command.sh), so the launch flag order stays in
# sync with resurrect-panes.sh.

# Session-identity env vars to strip from a spawned same-type child (issue #294).
# A terminal launcher (tmux new-window/split-window, a new OS terminal) copies
# the parent shell's exported environment verbatim. When the spawner is itself a
# session of the SAME CLI type (e.g. a claude-code session running
# `agmsg spawn claude-code <name>`), the child inherits the parent's
# session-identity vars (claude-code's CLAUDE_CODE_SESSION_ID) and mistakes the
# parent's session for its own — every turn then fails with an Authentication
# error despite valid credentials. Unset them in the generated boot script so the
# child starts with a clean identity.
#
# This reads a dedicated `spawn_unset_env=` manifest key, NOT `detect=`. `detect=`
# names the vars whoami uses to recognize a live session of a type, but those are
# not always session-identity vars: gemini's `detect=GEMINI_API_KEY ...` is a
# CREDENTIAL, and unsetting it would break the spawned child's auth — the opposite
# of the fix. `spawn_unset_env=` lists only vars that are safe (and necessary) to
# drop on spawn; unset (the default) strips nothing.
SPAWN_UNSET_VARS="$(agmsg_type_get "$AGENT_TYPE" spawn_unset_env)"

# Extra CLI args for this type from the spawn options file (opt-in, see
# scripts/lib/spawn-options.sh). Read line-by-line — never word-split — so a
# value containing spaces stays a single token.
SPAWN_OPT_TOKENS=()
while IFS= read -r _spawn_opt_tok; do
  SPAWN_OPT_TOKENS+=("$_spawn_opt_tok")
done < <(agmsg_spawn_options_tokens "$AGENT_TYPE")

# Optional type-specific CLI flags are enabled only when the installed CLI
# advertises them. Skip monitor mode because its shim routes through --remote.
SPAWN_CLI_ARGS=()
_spawn_cli_args="$(agmsg_type_get "$AGENT_TYPE" spawn_args)"
if [ -n "$_spawn_cli_args" ]; then
  _spawn_delivery_status="$("$SCRIPT_DIR/delivery.sh" status "$AGENT_TYPE" "$PROJECT" 2>/dev/null || true)"
  if [ -n "$_spawn_delivery_status" ] && ! printf '%s\n' "$_spawn_delivery_status" | grep -qx 'mode: monitor'; then
    _spawn_cli_help="$("$CLI_PATH" --help 2>&1 || true)"
    for _tok in $_spawn_cli_args; do
      if printf '%s\n' "$_spawn_cli_help" | grep -Fq -- "$_tok"; then
        SPAWN_CLI_ARGS+=("$_tok")
      fi
    done
  fi
fi

# Resolve the node launcher path from the manifest (not hardcoded), if any.
SPAWN_AGENT=""
if [ -n "$SPAWN_LAUNCHER" ]; then
  NODE_BIN="${AGMSG_NODE_BIN:-$(command -v node 2>/dev/null || true)}"
  [ -n "$NODE_BIN" ] || die "'node' not found on PATH — spawning '$AGENT_TYPE' requires Node.js"
  type_dir="$(agmsg_type_dir "$AGENT_TYPE")" \
    || die "agent type '$AGENT_TYPE' is not registered (no scripts/drivers/types/$AGENT_TYPE/type.conf)"
  SPAWN_AGENT="$type_dir/$SPAWN_LAUNCHER"
  [ -f "$SPAWN_AGENT" ] || die "spawn launcher not found for '$AGENT_TYPE': $SPAWN_AGENT"
fi

# --- Resolve the team to join <name> into ---
# When --team is omitted, derive it from any team that already has an agent
# registered for this project (any type). Zero or many → require --team.
resolve_team() {
  [ -d "$TEAMS_DIR" ] || return 0
  local config_file team_name cfg_sql project_sql_in count_for_project
  local found=""
  # Read each config via readfile() and compare with SQL string literals rather
  # than `.param set` bindings: the sqlite3 shell's dot-command tokenizer does
  # NOT honour SQL '' escaping, so a value containing a single quote (a project
  # path like /tmp/pro'j) breaks `.param set`. SQL string literals do honour ''.
  project_sql_in=$(agmsg_project_sql_in_list "$PROJECT")
  for config_file in "$TEAMS_DIR"/*/config.json; do
    [ -f "$config_file" ] || continue
    # readfile() needs a native-Windows path — agmsg_sql_readfile_path converts and SQL-escapes it.
    cfg_sql=$(agmsg_sql_readfile_path "$config_file")
    team_name=$(agmsg_sqlite_mem \
      "SELECT json_extract(CAST(readfile('$cfg_sql') AS TEXT), '\$.name');")
    # Does any agent in this team have a registration for PROJECT (any type)?
    count_for_project=$(agmsg_sqlite_mem "
      WITH cfg AS (SELECT CAST(readfile('$cfg_sql') AS TEXT) AS json),
      agents AS (
        SELECT
          CASE
            WHEN json_type(json_extract(value, '\$.registrations')) = 'array' THEN json_extract(value, '\$.registrations')
            ELSE json_array(json_object('type', json_extract(value, '\$.type'), 'project', json_extract(value, '\$.project')))
          END AS registrations
        FROM cfg, json_each(json_extract(cfg.json, '\$.agents'))
      )
      SELECT COUNT(*)
      FROM agents, json_each(agents.registrations) AS r
      WHERE json_extract(r.value, '\$.project') IN ($project_sql_in);
    ")
    if [ "${count_for_project:-0}" -gt 0 ]; then
      found="${found:+$found
}$team_name"
    fi
  done
  printf '%s' "$found"
}

if [ -z "$TEAM" ]; then
  CANDIDATES="$(resolve_team)"
  CAND_COUNT=$(printf '%s' "$CANDIDATES" | grep -c . || true)
  if [ "$CAND_COUNT" -eq 1 ]; then
    TEAM="$CANDIDATES"
  elif [ "$CAND_COUNT" -eq 0 ]; then
    die "no team is registered for this project; pass --team <team>"
  else
    die "project belongs to multiple teams ($(printf '%s' "$CANDIDATES" | paste -sd, -)); pass --team <team>"
  fi
fi

# Role's session display name (#339): now that TEAM is final, join it to the
# agent name. Emitted into the boot script when the type declares name_arg.
SESSION_NAME="${TEAM}-${NAME}"

# Resume-or-fresh decision (#339): resumable session id, or empty for a fresh
# boot. All fail-open gates (force --fresh, no resume_arg, no record, stale/
# missing transcript) live in agmsg_role_resume_uuid (lib/boot-command.sh), so
# spawn and resurrect-panes.sh decide identically.
RESUME_UUID="$(agmsg_role_resume_uuid "$AGENT_TYPE" "$TEAM" "$NAME" "$PROJECT" "$FRESH")"

# --- Pre-flight: refuse if <name> is currently held by another live session ---
# The child's actas flow would refuse anyway; failing here avoids launching a
# process that immediately can't take its identity.
STATE="$(actas_lock_state "$TEAM" "$NAME" "" 2>/dev/null || echo free)"
case "$STATE" in
  other:*)
    die "actas '$NAME' in team '$TEAM' is held by a live session (${STATE#other:}); drop it there first" ;;
esac

# --- Pre-join so the child's actas just claims (no interactive team prompt) ---
# PROJECT here is the explicit spawn target (--project / $PWD), which may not be
# registered yet. Opt out of #92 pwd-resolution so join.sh registers exactly
# this path rather than rewriting it to the spawning session's own project.
AGMSG_RESOLVE_PROJECT=0 AGMSG_JOIN_REGISTER_PANE=0 "$SCRIPT_DIR/join.sh" "$TEAM" "$NAME" "$AGENT_TYPE" "$PROJECT" >/dev/null

# --- Build the boot script the new agent will run ---
# Rather than embed a multiply-escaped command string into each platform's
# terminal invocation, write the launch steps into a temp executable script
# and have every launcher simply *run that file*. This keeps quoting sane
# across tmux, macOS, Linux emulators, Windows Terminal, and custom templates,
# and on macOS it lets us use `open -a` (a plain app launch) instead of
# `osascript ... do script`, which goes through AppleEvents and triggers the
# Automation (TCC) permission prompts users otherwise have to approve.
#
# The agent CLIs accept an initial prompt as a positional argument and submit
# it as the session's first message; passing the actas command makes the new
# agent run the appropriate agmsg invocation on boot. We cd into the project
# first so a cross-project spawn lands in the right tree, and drop into an
# interactive shell afterwards so the window/pane stays open with the agent's
# final output. The command is named after the installed command, which the
# user may have customized at install time (install.sh --cmd). Derive it from
# the skill dir basename so a custom install (e.g. `m`) spawns the target
# type's prefix plus `m actas <name>` rather than a nonexistent hardcoded
# command.
#
# When --boot-prompt is given, append the task newline-separated so the agent claims
# its identity AND acts on the task in the same first turn. This is the only way
# to hand a one-shot goal to a codex peer, which has no Monitor and so never
# notices a message sent after it goes idle (see docs/codex-monitor-beta.md).
# Base actas prompt: `<cmd_prefix><cmd_name> actas <name>` (the cmd_prefix "/"
# vs "$" per-CLI subtlety and the custom-install command name live in
# agmsg_actas_prompt, lib/boot-command.sh, shared with resurrect-panes.sh). When
# --boot-prompt gives a task, append it newline-separated so the agent claims its
# identity AND acts on the task in the same first turn -- the only way to hand a
# one-shot goal to a codex peer, which has no Monitor.
ACTAS_PROMPT="$(agmsg_actas_prompt "$AGENT_TYPE" "$NAME")"
# Both templates parse --team; it scopes the child to $TEAM and shows the team
# in `ps` (same role name in two teams is otherwise indistinguishable there).
case "$AGENT_TYPE" in
  claude-code|codex) ACTAS_PROMPT="$ACTAS_PROMPT --team $TEAM" ;;
esac
if [ -n "$PROMPT" ]; then
  ACTAS_PROMPT="${ACTAS_PROMPT}
${PROMPT}"
fi

# Git Bash / MSYS path conversion rewrites exec args that look like absolute
# POSIX paths when invoking a native Windows binary: a '/<cmd> actas <name>'
# initial prompt reaches the CLI as 'C:/Program Files/Git/<cmd> actas <name>'
# and the agent never sees a valid skill invocation. Exclude args starting
# with the slash command from conversion. The exclusion is prefix-scoped on
# purpose — MSYS_NO_PATHCONV=1 would also stop converting genuine POSIX-path
# args (e.g. a node launcher's --project /e/...) that native CLIs rely on.
# Only the '/' prefix is path-shaped; '$'-prefixed prompts (#283) are never
# converted, and the variable is inert outside MSYS environments.
# cmd_prefix/cmd_name are resolved exactly as agmsg_actas_prompt does
# (lib/boot-command.sh) -- #344 moved that resolution into the helper, so the two
# inputs the guard needs are recomputed here rather than read from now-absent vars.
_msys_cmd_name="$(basename "$SKILL_DIR")"
_msys_cmd_prefix="$(agmsg_type_get "$AGENT_TYPE" cmd_prefix)"
[ -n "$_msys_cmd_prefix" ] || _msys_cmd_prefix="/"
MSYS_GUARD=""
if [ "$_msys_cmd_prefix" = "/" ]; then
  MSYS_GUARD="MSYS2_ARG_CONV_EXCL=/${_msys_cmd_name} "
fi

BOOT_DIR="${TMPDIR:-/tmp}/agmsg-spawn"
mkdir -p "$BOOT_DIR" 2>/dev/null || true
# Best-effort GC of boot scripts left behind by spawns whose window was closed
# before the script could remove itself (see the trailing rm below).
# GC matches both the bare and the .command-suffixed form (see the rename below).
find "$BOOT_DIR" -name 'boot-*' -type f -mtime +1 -delete 2>/dev/null || true
BOOT="$(mktemp "$BOOT_DIR/boot-XXXXXX")"
# macOS `open -a Terminal` (launch_macos_terminal) only runs a file as a shell
# script if it ends in .command, so rename there. Every other launcher invokes
# the script through bash (Linux/Windows Terminal) or runs it via its shebang
# (tmux) — and on Windows the .command extension makes Explorer/psmux open it in
# Notepad instead of executing it (#282), so keep the bare executable path.
case "$(uname -s)" in
  Darwin) mv "$BOOT" "$BOOT.command"; BOOT="$BOOT.command" ;;
esac
{
  echo '#!/usr/bin/env bash'
  # Preserve the spawner's PATH: GUI-launched backends (e.g. cmux.app) run this
  # boot command with macOS's minimal PATH, which lacks asdf/homebrew/.local —
  # so the CLI (and the codex shim's real-binary scan) wouldn't be found.
  printf 'export PATH=%q\n' "$PATH"
  printf 'cd %q || exit 1\n' "$PROJECT"
  # Mark the launched session as spawn-born (#339): the CLI inherits this, so the
  # actas flow knows the session is already named <team>-<agent> (name_arg) and
  # suppresses the "rename this session" tip meant for hand-started sessions.
  echo 'export AGMSG_SPAWNED=1'
  # Drop inherited same-type session-identity vars before exec'ing the CLI (#294).
  if [ -n "$SPAWN_UNSET_VARS" ]; then
    printf 'unset %s\n' "$SPAWN_UNSET_VARS"
  fi
  if [ -n "$SPAWN_AGENT" ]; then
    # Node-launcher path: pass the universal agmsg context + the actas prompt.
    # Type-specific config is the launcher's own default/env, so core stays
    # generic and names no add-on. Spawn-options tokens (if any) land before
    # --initial-input, same relative position as the direct-CLI path below.
    printf '%s%q %q \\\n' "$MSYS_GUARD" "$NODE_BIN" "$SPAWN_AGENT"
    printf '  --name %q \\\n' "$NAME"
    printf '  --team %q \\\n' "$TEAM"
    printf '  --project %q \\\n' "$PROJECT"
    for _tok in ${SPAWN_OPT_TOKENS[@]+"${SPAWN_OPT_TOKENS[@]}"}; do
      printf '  %q \\\n' "$_tok"
    done
    printf '  --initial-input %q\n' "$ACTAS_PROMPT"
  else
    # Direct-CLI launch:
    # `<cli> [<resume_arg> <uuid>] [<model_arg> <model_id>] [spawn-options...] [<name_arg> <name>] [<prompt_arg>] "/<cmd> actas <name>"`.
    # cli is emitted unquoted — it is trusted fixed-prefix manifest data (see
    # above) that may itself be several tokens (e.g. `opencode run --interactive`).
    # The resume head (#339) is emitted RIGHT AFTER the cli, before all other
    # args: mandatory for a subcommand-shaped resume (codex `resume <id>`),
    # harmless for a flag-shaped one (claude `--resume <id>`) -- see
    # agmsg_role_resume_head. model_arg is the manifest flag spelling (bare, not
    # %q-quoted); the model id and every spawn-options token are quoted. The
    # role-identity tail (name/prompt_arg + the actas prompt) is emitted by
    # agmsg_role_cli_args so its flag order matches resurrect-panes.sh.
    # MSYS_GUARD (#336) prefixes the CLI line as a command-local env assignment;
    # emitted with %s (not %q) so it stays an assignment, not a single token.
    printf '%s%s' "$MSYS_GUARD" "$CLI_BIN"
    agmsg_role_resume_head "$AGENT_TYPE" "$RESUME_UUID"
    for _tok in ${SPAWN_CLI_ARGS[@]+"${SPAWN_CLI_ARGS[@]}"}; do
      printf ' %q' "$_tok"
    done
    [ -n "$MODEL_ID" ] && printf ' %s %q' "$MODEL_ARG" "$MODEL_ID"
    for _tok in ${SPAWN_OPT_TOKENS[@]+"${SPAWN_OPT_TOKENS[@]}"}; do
      printf ' %q' "$_tok"
    done
    # Role-identity tail: name the session and pass the actas prompt. The actas
    # prompt runs in BOTH fresh and resume cases -- resume restores context only,
    # so the actas re-run re-establishes the watcher, the lock, and the active
    # FROM (claim is idempotent per sid).
    agmsg_role_cli_args "$AGENT_TYPE" "$SESSION_NAME" "$ACTAS_PROMPT"
    printf '\n'
  fi
  echo 'rm -f "$0" 2>/dev/null'   # self-clean once the agent exits
  echo 'exec "${SHELL:-/bin/bash}" -i'
} > "$BOOT"
chmod +x "$BOOT"

# ============================================================================
# Placement — every launcher just runs $BOOT.
# ============================================================================

record_spawn_placement() {
  local target_id="${1:?Usage: record_spawn_placement TARGET_ID}"
  local path
  path="$(agmsg_spawn_path "$TEAM" "$NAME")"
  mkdir -p "$(dirname "$path")" 2>/dev/null || true
  printf '%s\t%s\t%s\n' "$target_id" "$PROJECT" "$AGENT_TYPE" \
    > "$path" 2>/dev/null || true
}

record_spawn_pane_registry() {
  local backend="${1:?Usage: record_spawn_pane_registry BACKEND ADDR [SOCKET]}"
  local addr="${2:?Missing pane address}"
  local socket="${3:-}"
  local -a env_args

  env_args=(AGMSG_PANE_BACKEND="$backend" AGMSG_PANE_SELF="$addr")
  case "$backend" in
    wezterm)
      if [ -n "$socket" ]; then
        env_args+=(WEZTERM_UNIX_SOCKET="$socket")
      fi
      ;;
  esac

  env "${env_args[@]}" bash "$SCRIPT_DIR/pane.sh" register "$TEAM" "$NAME" "$AGENT_TYPE" "$PROJECT" >/dev/null \
    || die "failed to record pane registry for '$TEAM/$NAME' ($backend $addr)"
}

cmux_ref_from_output() {
  grep -Eo '(pane|surface):[^[:space:]]+' | tail -n 1
}

cmux_uuid_from_output() {
  # `cmux --id-format both` prints the UUID in parens after the ref, e.g.
  #   OK surface:13 (6E68397E-DC97-4C93-894E-681D2E4308A7) workspace:2 (...)
  grep -Eo '[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}' | head -n 1
}

herdr_pane_id_from_output() {
  # herdr pane split returns JSON with the created pane under result.pane.
  # Parse the explicit pane_id field; never infer a pane from list ordering.
  grep -Eo '"pane_id"[[:space:]]*:[[:space:]]*"[^"]+"' | tail -n 1 | sed -E 's/.*"pane_id"[[:space:]]*:[[:space:]]*"([^"]+)"/\1/'
}

launch_in_tmux() {
  # $TMUX is set (we are inside a tmux pane), but the `tmux` client binary
  # still has to be on PATH for split-window/new-window to work. In a
  # PATH-starved environment (e.g. spawned indirectly from cron/CI into a
  # tmux pane) it may be missing. Fail fast with a clear message rather than
  # aborting on a raw "tmux: command not found", and don't silently fall back
  # to an OS terminal — opening a separate window while inside tmux is more
  # confusing than an explicit error.
  command -v tmux >/dev/null 2>&1 \
    || die "\$TMUX is set but the tmux binary is not on PATH; add it to PATH, or run outside tmux to use the OS-terminal path"

  # On Windows (psmux), tmux launches processes via Windows APIs that do not
  # process shebang lines; an extensionless boot script is accepted but never
  # executed (#335). Wrap with `bash -l` — same pattern as launch_windows_terminal.
  local -a tmux_boot=("$BOOT")
  case "$(uname -s)" in
    MINGW*|MSYS*|CYGWIN*) tmux_boot=(bash -l "$BOOT") ;;
  esac

  # Name the window/pane after the agent rather than letting tmux fall back to
  # the boot script's filename (boot-XXXXXX). `automatic-rename off` keeps the
  # name from being clobbered once the boot script runs the CLI / drops to a
  # shell.
  local target_id target_pane
  if [ "$TMUX_TARGET" = "window" ]; then
    local window_out
    window_out="$(tmux new-window -P -F '#{window_id}	#{pane_id}' -n "$NAME" -c "$PROJECT" "${tmux_boot[@]}")"
    IFS=$'\t' read -r target_id target_pane <<< "$window_out"
    [ -n "$target_id" ] || die "tmux new-window did not return a window id"
    [ -n "$target_pane" ] || die "tmux new-window did not return a pane id"
    tmux set-window-option -t "$target_id" automatic-rename off 2>/dev/null || true
  else
    local dir="-h"; [ "$SPLIT" = "v" ] && dir="-v"
    target_id="$(tmux split-window "$dir" -P -F '#{pane_id}' -c "$PROJECT" "${tmux_boot[@]}")"
    target_pane="$target_id"
    tmux select-pane -t "$target_id" -T "$NAME" 2>/dev/null || true
  fi
  # Record placement so `despawn --force` can tear this member down even if its
  # watcher later can't respond to ctrl:despawn. tmux ids are self-describing:
  # %N = pane (kill-pane), @N = window (kill-window). See #109.
  record_spawn_placement "tmux:$target_id"
  record_spawn_pane_registry tmux "$target_pane"
}

launch_in_cmux() {
  command -v cmux >/dev/null 2>&1 \
    || die "cmux backend detected but the cmux binary is not on PATH"

  local from direction split_out split_ref surface_ref surface_uuid boot_cmd
  from="$(agmsg_pane_self cmux 2>/dev/null)" \
    || die "cmux backend detected but no current cmux surface could be identified"
  direction="right"; [ "$SPLIT" = "v" ] && direction="down"

  # `--id-format both` so we capture the surface UUID alongside the short ref.
  local workspace_id="${CMUX_WORKSPACE_ID:-}"
  if [ -n "$workspace_id" ]; then
    split_out="$(cmux --id-format both new-split "$direction" --surface "$from" --workspace "$workspace_id" --focus false | tr -d '\r')" \
      || die "cmux split failed"
  else
    split_out="$(cmux --id-format both new-split "$direction" --surface "$from" --focus false | tr -d '\r')" \
      || die "cmux split failed"
  fi
  split_ref="$(printf '%s\n' "$split_out" | cmux_ref_from_output)"
  [ -n "$split_ref" ] || die "cmux split did not return a pane or surface ref"

  case "$split_ref" in
    pane:*)
      local surface_out
      if [ -n "$workspace_id" ]; then
        surface_out="$(cmux --id-format both new-surface --type terminal --pane "$split_ref" --workspace "$workspace_id" --working-directory "$PROJECT" --focus true | tr -d '\r')" \
          || die "cmux terminal surface creation failed"
      else
        surface_out="$(cmux --id-format both new-surface --type terminal --pane "$split_ref" --working-directory "$PROJECT" --focus true | tr -d '\r')" \
          || die "cmux terminal surface creation failed"
      fi
      surface_ref="$(printf '%s\n' "$surface_out" | cmux_ref_from_output)"
      surface_uuid="$(printf '%s\n' "$surface_out" | cmux_uuid_from_output)"
      ;;
    surface:*)
      surface_ref="$split_ref"
      surface_uuid="$(printf '%s\n' "$split_out" | cmux_uuid_from_output)"
      ;;
    *)
      die "cmux split returned an unsupported ref: $split_ref"
      ;;
  esac
  [ -n "$surface_ref" ] || die "cmux terminal surface creation did not return a surface ref"

  # Pin the worker's self-identity to the surface we just created. Exporting
  # CMUX_SURFACE_ID alone is NOT enough: by the time the worker's `actas` runs,
  # its ambient CMUX_SURFACE_ID has been re-injected by cmux to a focus/session
  # dependent value (both workers end up reading the same one), so both
  # self-register the same addr and pane-push nudges one pane
  # (BUG-spawn-shared-pane-collision, and its recurrence). AGMSG_PANE_SELF is an
  # agmsg-only override that agmsg_pane_self returns FIRST, before any cmux env
  # lookup, and cmux never touches it — so it survives into the actas subprocess
  # and is authoritative + unique per spawn. Keep CMUX_SURFACE_ID too so backend
  # detection stays cmux.
  boot_cmd="$BOOT"
  if [ -n "${surface_uuid:-}" ]; then
    boot_cmd="export AGMSG_PANE_SELF=$surface_uuid CMUX_SURFACE_ID=$surface_uuid; exec $BOOT"
  fi

  # cmux registers a freshly split surface asynchronously, so an immediate
  # respawn-pane can fail with "Surface ref not found". Retry briefly; on final
  # failure close the orphan split so a caller's retry doesn't stack an extra
  # empty shell pane.
  local ws_args=() _try
  [ -n "$workspace_id" ] && ws_args=(--workspace "$workspace_id")
  # ponytail: fixed ~5s budget (25 x 0.2s); make it tunable if cmux gets slower.
  for _try in $(seq 1 25); do
    cmux respawn-pane --surface "$surface_ref" ${ws_args[@]+"${ws_args[@]}"} --command "$boot_cmd" >/dev/null 2>&1 && break
    if [ "$_try" -eq 25 ]; then
      cmux close-surface --force --surface "$surface_ref" ${ws_args[@]+"${ws_args[@]}"} >/dev/null 2>&1 || true
      die "cmux respawn-pane failed for $surface_ref"
    fi
    sleep 0.2
  done
  # Record placement by UUID (stable) when we have it; short refs can shift.
  record_spawn_placement "cmux:${surface_uuid:-$surface_ref}"
  record_spawn_pane_registry cmux "${surface_uuid:-$surface_ref}"

  if [ "${AGMSG_CMUX_EQUALIZE:-1}" != "0" ] && [ -n "$workspace_id" ]; then
    local equalize_params
    if ! equalize_params="$(agmsg_sqlite_mem "SELECT json_object('workspace_id', '${workspace_id//\'/\'\'}');" 2>/dev/null)" \
      || ! cmux rpc workspace.equalize_splits "$equalize_params" >/dev/null 2>&1; then
      echo "spawn: warning: cmux workspace split equalization failed" >&2
    fi
  fi
}

launch_in_wezterm() {
  command -v wezterm >/dev/null 2>&1 \
    || die "wezterm backend detected but the wezterm binary is not on PATH"

  local from socket direction pane_id
  from="$(agmsg_pane_self wezterm 2>/dev/null)" \
    || die "wezterm backend detected but no current wezterm pane could be identified"
  socket="$(agmsg_pane_socket wezterm)"
  direction="--right"; [ "$SPLIT" = "v" ] && direction="--bottom"

  if [ -n "$socket" ]; then
    pane_id="$(WEZTERM_UNIX_SOCKET="$socket" wezterm cli split-pane --pane-id "$from" --cwd "$PROJECT" "$direction" "$BOOT" | tr -d '\r')" \
      || die "wezterm split-pane failed"
  else
    pane_id="$(wezterm cli split-pane --pane-id "$from" --cwd "$PROJECT" "$direction" "$BOOT" | tr -d '\r')" \
      || die "wezterm split-pane failed"
  fi
  pane_id="$(printf '%s\n' "$pane_id" | sed '/^[[:space:]]*$/d' | tail -n 1)"
  [ -n "$pane_id" ] || die "wezterm split-pane did not return a pane id"
  record_spawn_placement "wezterm:$pane_id"
  record_spawn_pane_registry wezterm "$pane_id" "$socket"
}

launch_macos_terminal() {
  # `open -a` is a launch, not an AppleEvent, so it does not trip the
  # Automation (TCC) consent prompts that `osascript ... do script` does.
  # `-g`/`--background` keeps the newly opened terminal from stealing focus.
  # This path is taken whenever $TMUX is unset -- notably when the spawning
  # process itself has no tmux context (e.g. a GUI app, or any non-terminal
  # caller), where a foreground terminal popup interrupts whatever the user
  # is currently doing in the foreground app.
  local app="${1:-Terminal}"
  case "$app" in
    iterm|iterm2|iTerm|iTerm2) open -g -a iTerm "$BOOT" ;;
    *)                         open -g -a Terminal "$BOOT" ;;
  esac
}

launch_linux_terminal() {
  local term
  for term in x-terminal-emulator gnome-terminal konsole xfce4-terminal xterm; do
    command -v "$term" >/dev/null 2>&1 || continue
    case "$term" in
      gnome-terminal) gnome-terminal --working-directory="$PROJECT" -- "$BOOT" ;;
      konsole)        konsole --workdir "$PROJECT" -e "$BOOT" ;;
      *)              "$term" -e "$BOOT" ;;
    esac
    return 0
  done
  die "no supported terminal emulator found (tried gnome-terminal/konsole/xterm/...); set AGMSG_TERMINAL or run inside tmux"
}

launch_windows_terminal() {
  if command -v wt.exe >/dev/null 2>&1; then
    wt.exe new-tab bash -l "$BOOT"
    return 0
  fi
  if command -v wt >/dev/null 2>&1; then
    wt new-tab bash -l "$BOOT"
    return 0
  fi
  die "Windows Terminal (wt) not found; set AGMSG_TERMINAL or run inside tmux"
}

launch_with_template() {
  # User-supplied terminal command. `{cmd}` is replaced with the path to the
  # boot script (an executable file); if there is no placeholder, the path is
  # appended. Quote it so a TMPDIR with spaces still works.
  local q_boot; q_boot="$(printf '%q' "$BOOT")"
  local cmd
  if [[ "$TERMINAL_TMPL" == *"{cmd}"* ]]; then
    cmd="${TERMINAL_TMPL//\{cmd\}/$q_boot}"
  else
    cmd="$TERMINAL_TMPL $q_boot"
  fi
  bash -c "$cmd"
}

is_herdr_env() {
  [ "${HERDR_ENV:-}" = "1" ] && [ -n "${HERDR_PANE_ID:-}" ] \
    && command -v herdr >/dev/null 2>&1
}

# Extract one string field from a herdr JSON response by explicit path.
#
# herdr returns structured JSON, so the pane id must be addressed by path, not
# by text matching. A greedy regex over the whole response picks the LAST
# "pane_id" in it, which succeeds against a response carrying more than one
# pane object and hands back somebody else's pane — the caller would then
# rename it, run the boot script in it, and persist that id as the placement
# record. Key order is not a contract either: a reordered or nested field
# breaks a `[^}]*`-delimited match. sqlite3's JSON1 is already a core
# dependency (whoami.sh, api.sh), so address the value directly.
#
# Fail closed: invalid JSON, a missing path, a non-string value, or an empty
# string all yield empty output, and every caller treats empty as fatal.
herdr_json_str() {
  local resp="$1" path="$2" esc
  esc="$(printf '%s' "$resp" | sed "s/'/''/g")"
  agmsg_sqlite_mem "
    WITH raw(json) AS (SELECT '$esc'),
    doc(json) AS (SELECT CASE WHEN json_valid(json) THEN json END FROM raw)
    SELECT CASE
             WHEN json_type(json, '$path') = 'text'
             THEN json_extract(json, '$path')
           END
    FROM doc;
  " 2>/dev/null
}

launch_in_herdr() {
  command -v herdr >/dev/null 2>&1 \
    || die "herdr backend detected but the herdr binary is not on PATH"

  local new_id resp socket boot_cmd q_pane q_boot
  socket="$(agmsg_pane_socket herdr)"
  if [ "$TMUX_TARGET" = "window" ]; then
    local ws="${HERDR_WORKSPACE_ID:-}"
    if [ -z "$ws" ]; then
      echo "spawn: --window requested but \$HERDR_WORKSPACE_ID is not set; falling back to split" >&2
      TMUX_TARGET="pane"
      launch_in_herdr
      return $?
    fi
    resp="$(herdr tab create --workspace "$ws" --label "$NAME" --cwd "$PROJECT" 2>&1)" \
      || die "herdr tab create failed: $resp"
    new_id="$(herdr_json_str "$resp" '$.result.root_pane.pane_id')"
    [ -n "$new_id" ] || die "herdr tab create: could not read result.root_pane.pane_id from response: $resp"
  else
    local dir="right"; [ "$SPLIT" = "v" ] && dir="down"
    resp="$(herdr pane split "$HERDR_PANE_ID" --direction "$dir" --no-focus --cwd "$PROJECT" 2>&1)" \
      || die "herdr pane split failed: $resp"
    new_id="$(herdr_json_str "$resp" '$.result.pane.pane_id')"
    [ -n "$new_id" ] || die "herdr pane split: could not read result.pane.pane_id from response: $resp"
  fi
  herdr pane rename "$new_id" "$NAME" >/dev/null 2>&1 || true
  printf -v q_pane '%q' "$new_id"
  printf -v q_boot '%q' "$BOOT"
  boot_cmd="export AGMSG_PANE_SELF=$q_pane AGMSG_PANE_BACKEND=herdr; exec $q_boot"
  herdr pane run "$new_id" "$boot_cmd" 2>/dev/null \
    || die "herdr pane run failed for pane $new_id"
  record_spawn_placement "herdr:$new_id"
  record_spawn_pane_registry herdr "$new_id" "$socket"
}

launch_in_rex() {
  local rex_bin from resp new_id direction
  rex_bin="$(agmsg_pane_rex_bin)" || die "rex backend detected but the rex binary could not be found"
  from="$(agmsg_pane_self rex 2>/dev/null)" || die "rex backend detected but no current block could be identified"
  # Rex supplies the child's REX_BLOCK; inherited routing hints must not select the parent on a later spawn.
  local -a rex_boot=(env -u AGMSG_PANE_SELF -u TMUX -u TMUX_PANE -u HERDR_ENV -u HERDR_PANE_ID AGMSG_PANE_BACKEND=rex "$BOOT")
  if [ "$TMUX_TARGET" = "window" ]; then
    if ! resp="$("$rex_bin" --autostart=false window new "$NAME" -s "$from" -c "$PROJECT" --focus=false --json -- "${rex_boot[@]}" 2>&1)"; then
      echo "spawn: rex window new failed; falling back to split: $resp" >&2
      TMUX_TARGET="pane"
    fi
  fi
  if [ "$TMUX_TARGET" = "pane" ]; then
    direction="right"; [ "$SPLIT" = "v" ] && direction="below"
    resp="$("$rex_bin" --autostart=false split -b "$from" --split="$direction" -c "$PROJECT" --label "$NAME" --focus=false --json -- "${rex_boot[@]}" 2>&1)" \
      || die "rex split failed: $resp"
  fi
  new_id="$(herdr_json_str "$resp" '$.block_ids[0]')"
  [ -n "$new_id" ] || die "rex creation: could not read block_ids[0] from response: $resp"
  record_spawn_placement "rex:$new_id"
  record_spawn_pane_registry rex "$new_id"
}

place_and_launch() {
  # Priority: $TMUX (tmux-inside-herdr backward compat) → herdr → rex → OS terminal.
  if [ -n "${TMUX:-}" ]; then
    launch_in_tmux
    echo "spawned ${AGENT_TYPE} '${NAME}' in tmux (${TMUX_TARGET})"
    return 0
  fi

  if is_herdr_env; then
    launch_in_herdr
    echo "spawned ${AGENT_TYPE} '${NAME}' in herdr (${TMUX_TARGET})"
    return 0
  fi

  local pane_backend
  pane_backend="$(agmsg_pane_backend 2>/dev/null || printf 'none')"
  if [ "$pane_backend" = rex ]; then
    launch_in_rex
    echo "spawned ${AGENT_TYPE} '${NAME}' in rex (${TMUX_TARGET})"
    return 0
  fi

  # Outside tmux/herdr/rex, a {cmd} template wins outright on any OS.
  if [ -n "$TERMINAL_TMPL" ] && is_terminal_template "$TERMINAL_TMPL"; then
    launch_with_template
    echo "spawned ${AGENT_TYPE} '${NAME}' via custom terminal template"
    return 0
  fi

  case "$pane_backend" in
    cmux)
      launch_in_cmux
      echo "spawned ${AGENT_TYPE} '${NAME}' in cmux split"
      return 0
      ;;
    wezterm)
      launch_in_wezterm
      echo "spawned ${AGENT_TYPE} '${NAME}' in wezterm split"
      return 0
      ;;
    herdr)
      launch_in_herdr
      echo "spawned ${AGENT_TYPE} '${NAME}' in herdr split"
      return 0
      ;;
  esac

  case "$(uname -s)" in
    Darwin)
      # Default to the terminal the user is *currently* in, so spawning from
      # iTerm opens iTerm rather than jarringly launching Terminal.app. A bare
      # override (no {cmd}) is an explicit app-name hint and wins, e.g. "iterm".
      local mac_app="${TERMINAL_TMPL:-}"
      if [ -z "$mac_app" ]; then
        case "${TERM_PROGRAM:-}" in
          iTerm.app) mac_app="iterm" ;;
          *)         mac_app="Terminal" ;;
        esac
      fi
      launch_macos_terminal "$mac_app" ;;
    Linux)
      if [ -n "$TERMINAL_TMPL" ]; then
        die "AGMSG_TERMINAL/spawn.terminal must contain a {cmd} placeholder on Linux (got: $TERMINAL_TMPL)"
      fi
      # No display → cannot open a GUI terminal, and there is no tmux to fall
      # back to. The agent CLI needs an interactive terminal, so error.
      if [ -z "${DISPLAY:-}" ] && [ -z "${WAYLAND_DISPLAY:-}" ]; then
        die "headless environment: no tmux session and no display available — cannot open a terminal for ${CLI_BIN}. Run inside tmux, or set a {cmd} terminal template via AGMSG_TERMINAL."
      fi
      launch_linux_terminal ;;
    MINGW*|MSYS*|CYGWIN*)
      if [ -n "$TERMINAL_TMPL" ]; then
        die "AGMSG_TERMINAL/spawn.terminal must contain a {cmd} placeholder on Windows (got: $TERMINAL_TMPL)"
      fi
      launch_windows_terminal ;;
    *)
      die "unsupported platform '$(uname -s)' for the non-tmux path; run inside tmux or set a {cmd} terminal template via AGMSG_TERMINAL." ;;
  esac
  echo "spawned ${AGENT_TYPE} '${NAME}' in a new terminal window"
}

# Readiness handshake (#108). The spawned agent's actas flow starts its watcher
# in exclusive mode, which touches a ready sentinel once it's actually
# receiving. Block until that appears so the leader doesn't send a job into the
# cold-start window (before the watcher attaches) and lose it.
#
# Types with `monitor=no` do not produce a spawn-awaitable readiness sentinel, so
# skip the wait. That covers types with no Monitor at all (codex) AND types whose
# watcher attaches via the agent's own launch rather than a spawn-time sentinel
# (grok-build, whose monitor mode is real but not awaitable here) — receive there
# is poll-based or agent-launched anyway.
READY_PATH="$(agmsg_ready_path "$TEAM" "$NAME")"
if [ "$(agmsg_type_get "$AGENT_TYPE" monitor)" = "no" ] && [ "$WAIT_READY" = "1" ]; then
  WAIT_READY=0
  echo "spawn: '$AGENT_TYPE' has no spawn readiness handshake — skipping readiness wait (--no-wait implied)" >&2
fi

# Clear any stale sentinel before launching so we only observe THIS spawn's
# watcher attaching.
[ "$WAIT_READY" = "1" ] && rm -f "$READY_PATH" 2>/dev/null || true

place_and_launch

if [ "$WAIT_READY" = "1" ]; then
  waited=0
  while [ ! -e "$READY_PATH" ]; do
    if [ "$waited" -ge "$READY_TIMEOUT" ]; then
      echo "status=timeout name=${NAME} team=${TEAM} after=${READY_TIMEOUT}s"
      echo "spawn: '${NAME}' did not signal ready within ${READY_TIMEOUT}s — it may still be booting; re-spawn or raise --ready-timeout" >&2
      exit 3
    fi
    sleep 1
    waited=$((waited + 1))
  done
  echo "status=ready name=${NAME} team=${TEAM} after=${waited}s"
fi
