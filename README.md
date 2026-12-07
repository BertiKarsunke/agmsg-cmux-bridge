English | [한국어](README.ko.md) | [日本語](README.ja.md)

# agmsg-cmux-bridge

Terminal pane integration and a planner/scout/executor workflow for [fujibee/agmsg](https://github.com/fujibee/agmsg).

This fork adds send-time pane nudges, native terminal spawning and teardown, session-aware role routing, and a three-agent bootstrap. For core messaging, delivery modes, general usage, FAQ, script reference, sandbox configuration, architecture, plugins, building, and contributing, see the [upstream README](https://github.com/fujibee/agmsg/blob/main/README.md).

## Supported terminals

| Terminal | Pane-push | Spawn: pane / tab | `despawn --force` | Names | Detection / routing |
| --- | --- | --- | --- | --- | --- |
| tmux | Yes | Split by default; `--window` creates a window | `kill-pane` / `kill-window` | Spawned window or pane = role | `TMUX`, `TMUX_PANE` |
| cmux | Yes | Split with `--split h` or `v`; no new-tab spawn | `close-surface` | Workspace = team; tab (surface) = role | `CMUX_SURFACE_ID`, `CMUX_WORKSPACE_ID`; `cmux identify` |
| WezTerm / Kaku | Yes | Split with `--split h` or `v` | `kill-pane` | No automatic rename | `WEZTERM_PANE`, `WEZTERM_UNIX_SOCKET` / `KAKU_UNIX_SOCKET` |
| herdr | Yes | Split by default; `--window` creates a tab when `HERDR_WORKSPACE_ID` is set, otherwise splits | `pane close` | Workspace = team; pane = role | `HERDR_ENV=1`, `HERDR_PANE_ID`, `HERDR_SOCKET_PATH` |
| Rex | Yes | Split by default; `--window` creates a tab, falling back to a split on failure | `block close` | Tab (window) = team; pane (block) = role | `REX_BLOCK`, optional `AGMSG_REX_BIN` |
| Other OS terminals | No | OS window through `AGMSG_TERMINAL` / `--terminal` templates | Not guaranteed | No automatic rename | OS terminal selection / template |

`--split h` / `v` controls split direction. Rex maps these to `right` / `below`; an explicit `--window` takes precedence. Rex calls use `--autostart=false`, and liveness checks confirm block existence rather than process health.

Registration renames on cmux, herdr, and Rex are best effort and can be disabled with `AGMSG_PANE_RENAME=0`. Rex renames the tab even when several team roles share it; it leaves the session name alone. tmux's spawn-time role labels are separate from this registration setting.

Force teardown uses the placement recorded by `spawn`; manually opened agents do not have that record. Graceful `despawn` needs a receiving watcher, so Codex sessions without one may need `--force`.

## Fork features

### Send-time pane-push

After storing a message, `send.sh` checks the recipient's registered pane and injects an inbox-check prompt. It checks pane liveness and warns when roles share an address. The stored message remains available if pane-push fails.

Set `AGMSG_PANE_PUSH=0` to disable injection. `AGMSG_PANE_COMMIT_DELAY` controls the delay between typing and the two Enter presses (default: `0.4` seconds).

Inspect or repair a role's pane registration with:

```bash
bash ~/.agents/skills/agmsg/scripts/pane.sh register <team> <role> [type] [project] [owner]
bash ~/.agents/skills/agmsg/scripts/pane.sh status <team> <role>
bash ~/.agents/skills/agmsg/scripts/pane.sh doctor <team> <role>
bash ~/.agents/skills/agmsg/scripts/pane.sh test --timeout 15 <team> <role>
bash ~/.agents/skills/agmsg/scripts/pane.sh unregister <team> <role>
```

`status` and `doctor` default to teams associated with the current project; use `--all` for all registrations. `test` checks whether the agent consumes a probe, with a default timeout of `15` seconds (`AGMSG_PANE_TEST_TIMEOUT`).

### Pane lifecycle and team scope

Join, `actas`, and session-bound turn inbox checks register or refresh the role's current pane. Graceful exit clears that session's pane registrations while preserving registrations owned by another session. A different or ownerless writer cannot replace a live owner's registration; a dead owner can be replaced.

`AGMSG_JOIN_REGISTER_PANE=0` skips join-time registration. `AGMSG_PANE_OWNER` supplies the owner token; `AGMSG_PANE_BACKEND` and `AGMSG_PANE_SELF` override backend detection and pane selection.

Team selection prefers explicit `--team`, then a valid session binding, then the resolved project basename. Multiple teams and roles can share a project. A selected role scopes sending, receiving, and pane refresh to its team-role pair; stored registrations alone do not select a session's role.

### Native spawn and despawn

This fork extends native placement to cmux, WezTerm/Kaku, herdr, and Rex. Child panes are registered immediately. cmux retries while a new surface becomes available, closes orphan splits after final failure, and attempts pane-size equalization when the workspace ID is available. Set `AGMSG_CMUX_EQUALIZE=0` to skip equalization.

Spawn starts a **fresh session by default**; use `--resume` to restore the role's previous conversation when available. Child boot prompts include `--team`. Spawned Codex receives `--no-daemon` when supported and its known delivery mode is not `monitor`.

For example, in a Claude Code planner session:

```text
/agmsg spawn codex reviewer --team myteam
/agmsg spawn codex reviewer --team myteam --resume
/agmsg despawn reviewer --force
```

The first two commands show alternative launches. Terminal-specific placement and force teardown behavior are listed above; see [upstream usage](https://github.com/fujibee/agmsg/blob/main/README.md) for the shared command syntax.

### Three-role bootstrap and role guidance

`agmsg-setup.sh` starts a Claude Code `planner`, Codex `scout`, and Codex `executor` sequentially through `spawn.sh`. It stops at the first failed spawn and reports the failed type/role. The project defaults to the current directory.

The installer also adds managed role guidance from [role-docs/](role-docs/) to Claude and Codex entry points, using [scripts/lib/role-docs-install.sh](scripts/lib/role-docs-install.sh). Roles activate only after an explicit assignment or team-start request. User content outside managed blocks and conflicting unmanaged companion files is preserved.

### Role-specific spawn options

Fresh installs and updates create these files only when absent, preserving existing settings:

| File under `~/.agmsg/config/` | Codex reasoning | Included permission option |
| --- | --- | --- |
| `spawn_options.scout.yaml` | `medium` | `--dangerously-bypass-approvals-and-sandbox` |
| `spawn_options.executor.yaml` | `high` | `--dangerously-bypass-approvals-and-sandbox` |

Edit the files to choose the permissions you want. Select one with `AGMSG_SPAWN_OPTIONS_FILE` when spawning a role separately:

```bash
AGMSG_SPAWN_OPTIONS_FILE="$HOME/.agmsg/config/spawn_options.scout.yaml" \
  bash ~/.agents/skills/agmsg/scripts/spawn.sh codex scout --team myteam --project "$PWD"
```

The bootstrap does not choose these files per role. Without an override, spawn reads the shared `~/.agmsg/config/spawn_options.yaml`.

### Team status and notifications

`team` tags members as `[live]`, `[stale]`, or `[unknown]`. Listing is read-only by default. `AGMSG_GC_ON_LIST=1` also removes members proven stale on this host; unknown members and panes on other hosts are preserved.

New joins send best-effort notices to `AGMSG_TEAM_LEADER` (default: `planner`); `AGMSG_ANNOUNCE_JOIN=0` disables them. `AGMSG_LEAVE_ON_EXIT=1` opts into removing the project/type registration on graceful session exit. It does not handle crashes and does nothing when multiple identities make the role ambiguous. This team-membership cleanup is separate from owner-protected pane cleanup.

## Install this fork

Requirements: `bash`, `sqlite3`, and the CLI for each agent you want to launch. The three-role bootstrap needs Claude Code and Codex.

```bash
git clone https://github.com/BertiKarsunke/agmsg-cmux-bridge.git
cd agmsg-cmux-bridge
bash install.sh --cmd agmsg
```

The default skill location is `~/.agents/skills/agmsg/`. Restart your agent CLI after installation. The upstream npm package, marketplace install, and this checkout's `setup.sh` install upstream; use the checkout's `install.sh` for this fork.

To update an existing fork install:

```bash
git pull
bash install.sh --update
```

## Quick start: planner / scout / executor

From the project directory in a supported terminal, run:

```bash
bash ~/.agents/skills/agmsg/scripts/agmsg-setup.sh myteam --project "$PWD"
```

This launches the three roles in native panes where available. In the planner's Claude Code session, send tasks to the workers through `/agmsg`; in Codex, use `$agmsg`. The installed role guidance defines the planner's delegation flow, the scout's compact MAP reports, and the executor's TASK/DONE contract. Use explicit team selection when switching roles, for example `$agmsg actas executor --team myteam`.

If installed under another command name, replace `agmsg` in skill paths and agent commands with that name.

## Fork environment variables

| Variable | Default | Effect |
| --- | --- | --- |
| `AGMSG_PANE_PUSH` | `1` | Send-time pane injection; `0` disables it. |
| `AGMSG_PANE_COMMIT_DELAY` | `0.4` | Seconds between injected text and the two Enter presses. |
| `AGMSG_PANE_TEST_TIMEOUT` | `15` | Probe timeout in seconds; `pane.sh test --timeout` overrides it. |
| `AGMSG_PANE_RENAME` | `1` | Best-effort registration rename on cmux, herdr, and Rex; `0` disables it. |
| `AGMSG_REX_BIN` | Unset | Rex executable override; otherwise search `PATH`, then the macOS app bundle. |
| `AGMSG_JOIN_REGISTER_PANE` | `1` | Join-time pane registration; `0` skips it. |
| `AGMSG_PANE_OWNER` | Unset | Owner token for pane registration unless supplied explicitly. |
| `AGMSG_PANE_BACKEND` | Auto-detected | Override the pane backend. |
| `AGMSG_PANE_SELF` | Auto-detected | Override the current pane address. |
| `AGMSG_CMUX_EQUALIZE` | `1` | Equalize cmux panes after spawn when possible; `0` disables it. |
| `AGMSG_SPAWN_OPTIONS_FILE` | `~/.agmsg/config/spawn_options.yaml` | Select an options file, including the fork's scout/executor templates. |
| `AGMSG_TEAM_LEADER` | `planner` | Recipient of best-effort new-member notices. |
| `AGMSG_ANNOUNCE_JOIN` | `1` | Join announcements; `0` disables them. |
| `AGMSG_LEAVE_ON_EXIT` | `0` | `1` opts into team-membership cleanup on graceful exit. |
| `AGMSG_GC_ON_LIST` | `0` | `1` opts into removing locally stale members during `team` listing. |

Terminal-provided variables are listed in the support table. For shared upstream configuration, see the [upstream README](https://github.com/fujibee/agmsg/blob/main/README.md).

## Sync with upstream

From a clean checkout with an `upstream` remote pointing to `https://github.com/fujibee/agmsg.git`, run:

```bash
bash update-upstream.sh
```

The helper enables Git `rerere`, fetches `upstream`, and merges `upstream/main`. It refuses a dirty working tree and reports conflicts for manual resolution. Follow [MERGE.md](MERGE.md) for conflict handling and post-merge checks.

## Credits and license

Based on [fujibee/agmsg](https://github.com/fujibee/agmsg). The pane integration pattern comes from [paichi/cmux-bridge](https://github.com/paichi/cmux-bridge). Both are MIT licensed.

See [CREDITS.md](CREDITS.md) for attribution and [LICENSE](LICENSE) for the MIT license text.
