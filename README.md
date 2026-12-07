English | [한국어](README.ko.md) | [日本語](README.ja.md)

# agmsg-cmux-bridge

Cross-agent messaging for CLI AI agents. No daemon, no network, no complexity.

## Summary

agmsg-cmux-bridge is a fork of [fujibee/agmsg](https://github.com/fujibee/agmsg) that bridges CLI AI agents with tmux/cmux/WezTerm/Kaku/herdr/Rex turn-mode pane-push: Claude Code, Codex, Gemini CLI, and other agents can message each other through local SQLite without a daemon or network service.

## What This Fork Adds

The original agmsg stores and reads messages through local scripts and SQLite. This fork adds best-effort turn-mode pane-push: after `scripts/send.sh` stores a message, it checks whether the recipient has a registered tmux, cmux, WezTerm/Kaku, herdr, or Rex pane and injects a short prompt asking that agent to run its agmsg skill and read the inbox.

Pane registrations follow the role lifecycle:

- `scripts/join.sh` tries to register the current pane after the agent joins a team.
- For Claude Code, `scripts/actas-claim.sh` refreshes the registration to the current pane after an `actas` claim succeeds.
- Turn-mode agents such as Codex, Gemini, Copilot, Cursor, OpenCode, Antigravity, and Hermes re-register the current pane with `scripts/pane.sh register` inside their own `actas` skill command flow.
- `scripts/reset.sh`, used by reset/drop flows, clears the pane registration for the removed role.
- On graceful session exit, the session clears its own pane registrations; registrations owned by another session are preserved.

That lets agmsg-cmux-bridge track the live pane for a role as the role joins, switches, and drops.

## How It Works

Pane support lives in `scripts/lib/pane.sh` and `scripts/pane.sh`. The backend is detected automatically: tmux uses `$TMUX_PANE` when `$TMUX` and `tmux` are available; cmux uses `cmux identify --json` and its `caller.surface_ref` value, with `$CMUX_SURFACE_ID` as a fallback; WezTerm/Kaku uses `$WEZTERM_PANE` and the `$WEZTERM_UNIX_SOCKET` or `$KAKU_UNIX_SOCKET` socket; herdr uses `$HERDR_PANE_ID` when `$HERDR_ENV=1` (including its configured socket). Herdr supports spawn, nudge, despawn, and doctor, and was verified with herdr 0.7.0.

Rex is detected from `$REX_BLOCK` when its CLI is available. Set `AGMSG_REX_BIN` to override the binary; otherwise agmsg searches `PATH`, then `/Applications/Rex.app/Contents/Helpers/Rex Server.rex/Contents/MacOS/rex`. Every call uses `--autostart=false`, so agmsg does not start a missing Rex server. Spawn defaults to `rex split` (`--split h` → `right`, `v` → `below`). Only an explicit `--window` opens a new tab labelled with the role via `rex window new`; it takes precedence when both options are given. Failed window creation falls back to a split. Despawn and watcher self-close use `rex block close`. Liveness checks block existence, not whether the process is still running; Rex split equalization is not supported. This follows the Rex 1.0.1 CLI contract and is verified with fake CLI tests; live Rex spawning and closing have not been verified.

On cmux and herdr, registration also attempts to name the workspace after the team and the tab/pane after the agent. On Rex, the session takes the team name and the block takes the agent name. A Rex window (UI tab) takes the agent name only when a successful block listing confirms that this block is its sole occupant; shared windows and failed or unrecognized listings leave the window name unchanged. Set `AGMSG_PANE_RENAME=0` to disable this best-effort rename.

After a successful cmux split spawn, agmsg makes a best-effort attempt to equalize the workspace's pane sizes when `CMUX_WORKSPACE_ID` is available. Set `AGMSG_CMUX_EQUALIZE=0` to disable this; unsupported or failed equalization only prints a warning.

Registrations are written under the installed skill directory as:

```text
run/pane.<team>.<name>.json
```

Each record stores the backend, pane address, project, agent type, registration timestamp, and optional `owner` session token. `scripts/pane.sh register` accepts `owner` as its fifth optional value. If an existing registration has a live owner, a different or ownerless writer is refused (`agmsg_pane_registry_write` returns `rc=3`; the CLI exits 1 with an explanatory error). The same owner may refresh its registration, and a dead owner may be replaced.

When pane-push is active, `scripts/send.sh` verifies that the registered pane is still alive and injects an inbox-check prompt. If another role in the same team has the same backend and pane address, `send.sh` prints a collision `WARNING` but keeps the stored message authoritative and continues the best-effort push. Injection sends the text, waits for `AGMSG_PANE_COMMIT_DELAY`, sends Enter, waits again, then sends a second Enter.

## Installation

Requirements: `bash` and `sqlite3`. macOS includes both; minimal Linux environments may need a package such as `sqlite3`.

Install from this checkout so the pane-push scripts are included (the upstream npm package and Claude Code plugin marketplace install `fujibee/agmsg` **without** the pane-push layer — don't use those for this fork):

```bash
git clone https://github.com/BertiKarsunke/agmsg-cmux-bridge.git
cd agmsg-cmux-bridge
./install.sh              # Interactive (asks command name, default: agmsg)
./install.sh --cmd m      # Non-interactive with custom command name
./install.sh --agent-type gemini    # Install a Gemini-oriented SKILL.md
./install.sh --agent-type opencode  # OpenCode-only: sets shared skill to OpenCode template
```

`install.sh` installs the skill to `~/.agents/skills/<cmd>/`, where `<cmd>` defaults to `agmsg`.

Fresh installs and `--update` create `~/.agmsg/config/spawn_options.scout.yaml` and `spawn_options.executor.yaml` only when absent, preserving existing files. These defaults include `--dangerously-bypass-approvals-and-sandbox`; select a role file with `AGMSG_SPAWN_OPTIONS_FILE`, and remove that option if you do not need it.

It also installs opt-in team-role guidance for Codex and Claude:

- a managed entry block in `~/.codex/AGENTS.md`, with companion references under `~/.codex/<cmd>/`;
- `~/.claude/CLAUDE-<cmd>.md` and a managed import block in `~/.claude/CLAUDE.md`.

These references activate only when the user explicitly assigns an agmsg role or asks to start the three-agent team. Merely loading or reviewing a document never joins a team or spawns a worker. Shared-file content outside the managed blocks is preserved. Existing unmanaged or malformed companion files are left byte-for-byte unchanged and reported as skipped; resolve the warning yourself if you want agmsg to own that path.

The **command name** determines:
- Skill folder: `~/.agents/skills/<cmd>/`
- Claude Code / Copilot CLI: `/<cmd>`
- Codex / Gemini CLI / Antigravity: `$<cmd>`

After install, **restart your agent** (Claude Code / Codex / Gemini CLI / Copilot CLI / Antigravity / OpenCode) so it picks up the new skill.

### Windows: Git Bash & Codex

agmsg's implementation is the Bash script set under `scripts/`, so on Windows the
scripts run through **Git Bash** (Git for Windows, with `sqlite3` available on the
Git Bash PATH). There is no PowerShell reimplementation.

- In Windows environments, Claude Code naturally works with Bash/Git Bash for
  these script calls, but native Windows Codex commands and hooks often start
  from PowerShell. Keep the actual agmsg execution path pinned to Git Bash so
  all agents share the same `$HOME` and SQLite database.
- **Codex delivery hooks** are wrapped automatically. On native Windows Codex runs
  hook commands via PowerShell, which cannot execute a bare `.sh` path, so agmsg
  emits a `commandWindows` entry that invokes Git Bash (`& $bash -lc '...'`). No
  setup needed — see `windows_wrap()` in `scripts/delivery.sh`.
- **Interactive / agent-typed commands** call the scripts through Git Bash, e.g.
  `bash -lc 'scripts/whoami.sh "$(pwd)" codex'`.
- Heads-up: a bare `bash` in PowerShell usually resolves to the **WSL** shim
  (`WindowsApps\bash.exe`), which has a separate `$HOME` and database — agents
  would then talk to a different DB than Claude Code. Pin Git Bash in your
  PowerShell profile so everything shares one database:

  ```powershell
  Set-Alias bash 'C:\Program Files\Git\bin\bash.exe'
  ```

## First run

Open your project in your agent (Claude Code, Codex, Gemini CLI, etc.) and run:

```
/agmsg              # Claude Code, Copilot CLI
$agmsg              # Codex, Gemini CLI, Antigravity
```

Team selection prefers an explicit `--team`, then a valid current-session binding, then the resolved project basename. On first use, select an **agent name** for the selected team (joining or creating it as needed); stored registrations alone do not establish this session's role. An explicit `whoami.sh --team` never falls back to another team. After that, talk to your agent naturally:

- *"send alice a message saying the deploy is done"*
- *"check my messages"*
- *"who's on the team"*

The agent picks the right subcommand and runs it for you. You don't need to memorize anything below — the script reference further down is for automation, scripts, and CI.

For renaming a team, leaving, joining the same team from a second project, or clearing a project's registrations, see [docs/teams.md](docs/teams.md).

### Multiple roles per project (`actas` / `drop`)

Same project, same agent type, different role — for example a `tech-lead` identity for architecture reviews and a `biz-analyst` identity for requirements work, both living on top of the same workspace. Toolset and assets are shared; only the role differs.

```
/agmsg actas tech-lead     # switch to tech-lead (creates it if not yet registered)
/agmsg actas biz-analyst   # switch to biz-analyst
/agmsg drop biz-analyst    # remove the role from this project
```

`actas <name>` is **exclusive across sessions**: it switches both sending and receiving to `<name>`, claims a lock that stops peer sessions from subscribing to the same name, and refuses if another session already holds it. `drop` releases the lock. If a lock gets stuck, drop the role from the holding session or end that session.

The selected team and name scope the `actas` claim and monitor watcher, including when restoring a role. Turn delivery and pane refresh use the session-bound pair when available; without a binding, turn delivery falls back to all registered pairs and skips pane refresh.

See [docs/actas.md](docs/actas.md) for the full mechanics — exclusivity model, recovery, liveness / PID recycling, Codex caveat.

### Spawn a new agent (`spawn`)

Where `actas` switches *this* session to a different role, `spawn` brings up a **separate agent process** that takes a role on boot — handy for fanning out collaborators.

```
/agmsg spawn codex reviewer            # new codex agent, joins and becomes "reviewer"
/agmsg spawn claude-code alice --window  # new claude-code agent in a fresh tmux window
/agmsg spawn codex reviewer --boot-prompt "review the diff on this branch"  # joins AND starts the task
```

`spawn <type> <name>` pre-joins `<name>`, then launches the target CLI with the actas slash command (`/<your-command> actas <name>`, matching your install command name) as its initial prompt. It opens a native pane in **tmux**, **cmux**, **WezTerm/Kaku**, **herdr**, or **Rex** when available; otherwise it opens a new **OS terminal** window. In tmux, `--window` opens a new window, and `--split h|v` controls the split direction. Rex defaults to a split (`h` → `right`, `v` → `below`); only `--window` opens a new tab, taking precedence if both options are supplied.

After a cmux split, `respawn-pane` is attempted up to 25 times at 0.2-second intervals; final failure closes the created surface. Spawned Codex agents automatically receive `--no-daemon` when their CLI supports it and the delivery mode is known and is not `monitor`.

Pass `--boot-prompt <text>` to hand the new agent an initial task: the boot prompt becomes the actas slash command followed (newline-separated) by your text, so the agent claims its identity **and** acts on the task in the same first turn. This is the only way to give a one-shot goal to a **codex** peer, which has no Monitor and so never notices a message you `send` after it goes idle.

By default `spawn` **blocks until the new agent is actually listening** — its watcher attaches and touches a readiness sentinel — then prints `status=ready`, so you can send work the moment `spawn` returns without losing it to the agent's cold start. Use `--no-wait` for fire-and-forget, or `--ready-timeout <secs>` to bound the wait (default 90; on timeout it prints `status=timeout` and exits 3 so a caller can re-spawn). Codex skips the wait (it has no Monitor).

Options: `--boot-prompt <text>` (initial task; see above), `--project <path>` (default: current project), `--team <team>` (auto-resolved when the project has a single team), and `--terminal <tmpl>` / `$AGMSG_TERMINAL` / config `spawn.terminal` to override the terminal command on the non-tmux path (a `{cmd}` placeholder is replaced with the path to the generated boot script). On macOS the default opens whichever terminal you're currently in (iTerm or Terminal, via `$TERM_PROGRAM`) using `open -a` — a plain app launch, so it does **not** trigger the Automation/AppleScript permission prompts that scripting the terminal directly would.

To always pass a given agent type extra CLI flags on spawn (e.g. a default permission mode or sandbox policy), set them in a YAML **spawn options** file — one section per type, a flat `--flag: value` map underneath. Path: `$AGMSG_SPAWN_OPTIONS_FILE`, else `~/.agmsg/config/spawn_options.yaml`; a missing file or section is a no-op.

```yaml
claude-code:
  --permission-mode: acceptEdits

codex:
  --sandbox: workspace-write
  --ask-for-approval: on-request
```

Eight of the nine agent types are spawnable — `claude-code`, `codex`, `grok-build`, `cursor`, `gemini`, `antigravity`, `copilot`, `opencode`. `hermes` is not: its CLI has no mode that starts an interactive session pre-seeded with an initial prompt (#279). macOS is the primary target; Linux and Windows are best-effort (please open an issue/PR if your terminal isn't handled). Headless environments — no tmux **and** no usable terminal — error out, since the agent CLIs need an interactive terminal.

### Bootstrap planner, scout, and executor (`agmsg-setup.sh`)

In a cmux session, bootstrap the standard three-agent layout with:

```bash
~/.agents/skills/agmsg/scripts/agmsg-setup.sh <team> [--project <path>]
```

The project defaults to `$PWD`. The wrapper calls `spawn.sh` sequentially for `claude-code planner`, `codex scout`, and `codex executor`, reusing spawn's join, pane pinning, and placement behavior. It stops at the first failed spawn, identifies the failed type/role, and exits non-zero.

### Tear down a spawned agent (`despawn`)

`despawn` is the inverse of `spawn` — it cleanly tears down a member you brought up.

```
/agmsg despawn reviewer          # graceful: the member drops its role and closes its own pane
/agmsg despawn alice --force     # force: tear it down from here when its watcher can't respond
```

By default `despawn <name>` is **graceful**: it sends a `ctrl:despawn` control message to `<name>`, whose watcher drops its own role (releasing the actas lock and registration) and closes its own tmux pane — ending the agent. It blocks until the role is released, up to `--timeout <secs>` (default 30), then prints `status=ok`. If the member's watcher never responds it prints `status=timeout` and exits 3 — retry with `--force`.

`--force` skips the message and tears the member down from the placement recorded at spawn time: it kills the member's tmux pane/window and drops its registration. Use it when the member's watcher can't respond — a dead watcher, or a **codex** member (no Monitor, so graceful has nothing to act on). A member started by hand (no spawn placement record) can't be `--force`d; despawn says so and leaves it for you to close.

Despawn only acts on the named member — the session running `despawn` is never torn down, and a broad-subscription watcher ignores a `ctrl:despawn` aimed at another role.

### Bring a role back with its context (session resume)

A role remembers the session that last embodied it: sessions are named
`<team>-<agent>`, and `spawn` **boots a brand-new session by default**; pass
`--resume` to bring a role back into its prior conversation after a `despawn`,
crash, or restart. With
[tmux-resurrect](https://github.com/tmux-plugins/tmux-resurrect), one `~/.tmux.conf`
line re-seats every role pane into its session after a tmux-server restart.

See **[docs/session-resurrect.md](docs/session-resurrect.md)** for the tmux-resurrect
setup, how it resolves each pane, what does and doesn't come back automatically, and
the manual fallback.

## Delivery modes

How incoming messages reach your agent. Pick one at first join via the prompt, or change it later with `/agmsg mode <name>`.

| mode | mechanism | latency | who it's for |
|---|---|---|---|
| **`monitor`** (default on Claude Code; on OpenCode with the opencode-sentinel plugin) | SessionStart hook → Monitor tool → blocking SQLite stream | ~5s | Claude Code users wanting real-time push |
| **`turn`** (default on Codex / Copilot CLI / OpenCode without the plugin) | Stop hook fires `check-inbox.sh` between assistant turns | until your next interaction | Codex / Copilot CLI / OpenCode users not running monitor; Claude Code users on a quieter loop |
| **`both`** | monitor primary, turn as per-session safety net | ~5s; falls back to turn-end on watcher failure | belt-and-suspenders |
| **`off`** | no automatic delivery | manual `/agmsg` only | minimalists |

### Picking a mode

```
/agmsg mode monitor    — switch this project to real-time push (Claude Code)
/agmsg mode turn       — switch to between-turns checking
/agmsg mode both       — monitor with turn as a safety net
/agmsg mode off        — manual /agmsg only
/agmsg mode            — show current mode
```

Settings are per-project. Each `<project>/.claude/settings.local.json` gets exactly the hooks the chosen mode needs — repeated `set` calls are idempotent.

**Monitor priming**: in `monitor` mode, the receiving agent doesn't react to its first inbound message until it has taken at least one turn this session. If you've just started a fresh session and a teammate has already sent something, nudge the agent with any short message ("hi") to prime it — subsequent messages stream in real time.

### Migrating from legacy `hook on/off`

`hook on` is now a thin alias for `mode turn` (with a one-line deprecation hint). To switch to real-time push:

```
/agmsg mode monitor
```

The command updates `db/config.yaml`, rewrites the project's hook entries, and prints an `AGMSG-DIRECTIVE` that activates `monitor` in the current session — no agent restart needed.

## Usage

### Claude Code

```
/agmsg                                  — check inbox (all teams)
/agmsg history                          — message history
/agmsg team                             — list team members
/agmsg send <agent> <message>           — send message
/agmsg mode <monitor|turn|both|off>     — switch delivery mode
/agmsg mode                             — show current mode
/agmsg actas <name>                     — switch to another role in this project (create if needed)
/agmsg drop <name>                      — remove a role from this project
/agmsg spawn <type> <name>              — launch a new agent (claude-code/codex) that takes <name>
/agmsg despawn <name> [--force]         — tear down a member you spawned (graceful, or --force)
/agmsg hook on | off                    — legacy aliases (mode turn | off)
/agmsg version                          — show the installed version (git-describe provenance)
/agmsg reset                            — clear current project registration
```

### Codex

```
$agmsg                          — or /skills → agmsg
```

Codex supports `mode monitor` through an app-server bridge, plus `mode turn` and `mode off`.

Codex's default no-argument `$agmsg` action is inbox-only: it does not automatically register a pane from an incoming nudge. Pane registration happens when `actas <name>` explicitly switches roles, or when `pane register` is explicitly run for the session's active AGENT; never register every identity or a role merely named by a nudge.

> ⚠️ **Monitor mode changes how Codex starts — enable it knowing that.** Codex has no Monitor tool, so `mode monitor` prints a shell function that makes `codex` route through agmsg's monitor shim in your interactive shell. In monitor-mode projects the shim routes interactive launches through a bridge that turns incoming agmsg messages into turns on the current Codex thread; `codex exec` and non-monitor projects pass straight through to the real Codex. It depends on Codex app-server behavior and has a known limitation (orphans on TUI close — #149).

If you prefer a global PATH shim, run `~/.agents/skills/<cmd>/scripts/drivers/types/codex/codex-shim-install.sh install` and put `~/.agents/bin` before the real Codex binary on PATH. You can also launch with `~/.agents/skills/<cmd>/scripts/drivers/types/codex/codex-monitor.sh`. Codex sandboxing must allow writes to the skill's `db/`, `teams/`, and `run/` dirs — `install.sh` configures those `writable_roots` when `~/.codex/config.toml` exists. Setup notes and internals: [docs/codex-monitor-beta.md](docs/codex-monitor-beta.md).

### GitHub Copilot CLI

```
/agmsg                          — invokes the agmsg skill
```

The Copilot installer drops a `SKILL.md` at `~/.copilot/skills/agmsg/` so `/agmsg` is auto-discovered. Per-project hooks live at `<project>/.github/hooks/agmsg.json`. Copilot CLI has no Monitor-tool equivalent, so only `mode turn` and `mode off` are supported. Asking for `monitor` or `both` is rejected with an error.

### OpenCode

```
$agmsg
```

Install with `./install.sh` (when `~/.config/opencode/` exists, the OpenCode-typed skill is placed automatically alongside the default Codex-typed shared skill). Use `--agent-type opencode` only for OpenCode-only environments where Codex is not installed. OpenCode supports `mode monitor` (via the external [`opencode-sentinel`](https://github.com/tsukimiya/opencode-sentinel) plugin; without it the rule instructs a fallback to turn mode, which the agent follows rather than agmsg enforcing it), `mode turn`, and `mode off`. `spawn opencode` is available via `opencode --prompt` (TUI mode, which stays resident after the boot prompt's turn). `both` is not supported.

This makes OpenCode useful as a local coding agent, including configurations backed by local providers such as Ollama.

See [docs/opencode.md](docs/opencode.md) for full setup instructions.

### Shell (any agent)

```bash
~/.agents/skills/<cmd>/scripts/send.sh <team> <from> <to> "<message>" [--force]
~/.agents/skills/<cmd>/scripts/inbox.sh <team> <agent_id>
~/.agents/skills/<cmd>/scripts/history.sh <team> [agent_id] [limit]
~/.agents/skills/<cmd>/scripts/team.sh <team>
~/.agents/skills/<cmd>/scripts/whoami.sh <project_path> <type>
~/.agents/skills/<cmd>/scripts/delivery.sh set <mode> <type> <project_path>
~/.agents/skills/<cmd>/scripts/delivery.sh status [<type> <project_path>]
~/.agents/skills/<cmd>/scripts/reset.sh <project_path> <type> [agent_id]
```

`send.sh` takes four positional arguments — `<team> <from> <to> "<message>"` — plus an optional trailing `--force`. Quote the message so the shell sees it as one argument; an unquoted message with spaces will be misparsed. Both `from` and `to` must already be registered in `<team>`; an unregistered name errors out (listing the currently registered names) instead of silently storing an undeliverable message. Pass `--force` to bypass this check for an intentional pre-registration send.

## FAQ / Design notes

**Is this MCP? Do I need an MCP server?**

No. agmsg is standalone — `bash` + `sqlite3`, no server, no daemon, no network. The two stacks are orthogonal: you can run agmsg alongside any MCP setup you already have.

**Concurrent writes to the same channel — do they conflict?**

The store is SQLite in WAL mode. Multiple readers and a single writer coexist; writes are short and serialized at the file level. In practice, two agents sending into the same team don't collide.

**Does SQLite guarantee turn order? Is there a lock or token?**

SQLite guarantees the ordering of the log itself — every row has a monotonic id and timestamp. Turn-taking between agents is a protocol-level concern, not enforced by the transport. The floor is intentionally dumb; the protocol lives in your prompts.

**Two Claude Code instances grab the same task — claim/lock?**

Not in v1. If two agents are subscribed to the same name, both see the same inbound message, and you'd need a protocol-level claim/lease to decide who acts. A claim table is on the roadmap; the `actas` exclusivity lock already prevents two *sessions* from holding the same role at once, which covers the most common form of this.

**Runaway loops — where does the stop condition live?**

At the protocol/prompt level, not the transport. Common pattern: include a max-turns or explicit done-signal instruction in the kickoff prompt ("stop after N exchanges", "reply DONE when complete"). agmsg won't cut a conversation off for you.

**What's carried on a handoff — context, diffs, or just text?**

Plain text. Messages are short — a sentence, a request, a path. Agents pass *summaries and references* (file paths, commit SHAs, issue numbers), not raw context. Transport is the message; semantic packing is up to the prompt.

**What if the output exceeds the receiver's context window?**

Use the summary + file-reference pattern: write the artifact to disk, send a one-line pointer. The DB stores messages, not files.

**Does it hold up with more than 2 agents?**

Yes. Teams are N-agent. The demo is 2 for clarity; larger rooms work the same way — we run our own 8-agent team on it.

**Does context persist across sessions?**

Yes. Messages live in SQLite and survive sessions. `history.sh <team>` replays the room.

**Can I re-seed a fresh agent from an old room?**

The message store is effectively a replay log. There's no one-shot "rehydrate from room X" command yet, but `history.sh` gives you the transcript and you can prompt a new agent with it. Treat persistence as the unlock that makes that possible.

**How do you pronounce it?**

"AG message" (ay-jee message), or spelled out as A-G-M-S-G. Either is fine.

## Update

```bash
cd agmsg-cmux-bridge
git pull
./install.sh --update
```

After installation, restart the agent CLI so it discovers the skill, then run `/agmsg` in Claude Code or `$agmsg` in Codex, Gemini CLI, Antigravity, or OpenCode.

Current `setup.sh` behavior is upstream-specific: it clones `https://github.com/fujibee/agmsg.git` at `${AGMSG_REF:-main}` and runs that checkout's `install.sh`. Use `setup.sh` only when you intentionally want the canonical upstream installer, unless it is changed to point at this fork.

The desktop app bundles the committed `app/AGMSG_CORE_REF`, not the working tree. Older pins remain buildable but do not gain managed role documents; the app receives this feature only after that pin is deliberately advanced to a release containing the helper and `role-docs/` sources.

## Script reference

Basic agmsg flow:

```bash
~/.agents/skills/agmsg/scripts/join.sh <team> <agent_name> <type> "$(pwd)"
~/.agents/skills/agmsg/scripts/send.sh <team> <from_agent> <to_agent> "<message>"
~/.agents/skills/agmsg/scripts/inbox.sh <team> <agent_name>
~/.agents/skills/agmsg/scripts/history.sh <team> [agent_name] [limit]
```

Pane commands:

```bash
~/.agents/skills/agmsg/scripts/pane.sh register <team> <name> [type] [project] [owner]
~/.agents/skills/agmsg/scripts/pane.sh status [--all | <team> <name>]
~/.agents/skills/agmsg/scripts/pane.sh doctor [--all | <team> <name>]
~/.agents/skills/agmsg/scripts/pane.sh lookup <team> <name>
~/.agents/skills/agmsg/scripts/pane.sh test [--timeout <seconds>] <team> <name>
~/.agents/skills/agmsg/scripts/pane.sh unregister <team> <name>
```

Command summary:

- `join.sh`: joins or creates a team and, when possible, registers the current pane for turn-mode pane-push.
- `send.sh`: stores a message in SQLite and nudges the recipient's registered pane when pane-push is enabled and the pane is alive; warns but continues when two roles share one pane address.
- `inbox.sh`: reads new messages for an agent and marks them as read.
- `history.sh`: prints message history for a team.
- `pane.sh register`: records the current tmux/cmux/WezTerm/Kaku/herdr/Rex pane for a role; a different or ownerless writer cannot replace a live-owned registration.
- `pane.sh status`: lists registrations for teams related to the current project, or one registration when team and name are supplied; `--all` lists all registrations.
- `pane.sh doctor`: diagnoses the backend and registrations with the same project, pair, or `--all` scope.
- `pane.sh lookup`: prints the registered backend, address, project, and type in a machine-readable form.
- `pane.sh test`: injects a test ping and reports whether the agent reads it as `responsive` or `unresponsive`; `--timeout` sets the wait in seconds.
- `pane.sh unregister`: removes the pane registration for a role.

A project can belong to multiple teams. Without a selected role, monitor and turn-mode delivery can process registered `(team, agent)` pairs for that project; a selected or session-bound role narrows delivery as described above.

## Uninstall

An `uninstall.sh` copy ships inside every install:

```bash
~/.agents/skills/agmsg/uninstall.sh              # Interactive (confirms each step)
~/.agents/skills/agmsg/uninstall.sh --yes        # Remove everything
~/.agents/skills/agmsg/uninstall.sh --keep-data  # Remove skill but keep DB and teams
```

(If you have a `git clone` checkout handy, `./uninstall.sh` from the repo root works the same way.)

Auto-detects installed skill directories and cleans up: skill files, slash commands, hooks, team configs, and only agmsg-owned role-document blocks/files. User content and unmanaged/conflicting role documents are preserved.

## Environment Variables

| Variable | Default | Purpose |
| --- | --- | --- |
| `AGMSG_TEAM_LEADER` | `planner` | Agent name that receives best-effort `[JOIN]` notices for new members; rejoining or a missing leader sends no notice. |
| `AGMSG_ANNOUNCE_JOIN` | `1` | Set to `0` to disable join announcement notices. |
| `AGMSG_PANE_PUSH` | `1` | Set to `0` to disable send-time pane injection while keeping normal SQLite messaging. |
| `AGMSG_PANE_RENAME` | `1` | Set to `0` to disable best-effort registration labels on cmux, herdr, and Rex. |
| `AGMSG_REX_BIN` | (unset) | Rex CLI executable path; overrides lookup on `PATH` and the macOS app bundle fallback. |
| `AGMSG_PANE_TEST_TIMEOUT` | `15` | Default wait in seconds for `pane.sh test`; overridden by `--timeout`. |
| `AGMSG_PANE_COMMIT_DELAY` | `0.4` | Delay, in seconds, between injected text and the two Enter key sends used to commit the prompt. |
| `AGMSG_LEAVE_ON_EXIT` | `0` | Set to `1` to clear this project/type's registration when the session ends (SessionEnd hook). Off by default — registrations normally survive restarts so an agent rejoins as the same role. Only fires on a graceful exit (a hard kill/crash skips the hook); no-ops when the project/type has more than one identity. Export it in your shell profile so the hook process inherits it. |
| `AGMSG_GC_ON_LIST` | `0` | Set to `1` to make `team.sh` also remove `[stale]` members (those whose pane marker proves their session died on this host) when it lists the team — the lazy backstop for the hard kills `AGMSG_LEAVE_ON_EXIT` can't catch. Off by default; `team.sh` otherwise only tags liveness, never mutates. Members with no marker (`[unknown]`, idle/persistent) or a pane on another host are never removed. |

## Credits and License

agmsg-cmux-bridge is based on [fujibee/agmsg](https://github.com/fujibee/agmsg), licensed under MIT. The pane integration pattern is borrowed from [paichi/cmux-bridge](https://github.com/paichi/cmux-bridge), also licensed under MIT.

See `CREDITS.md` for attribution details and `LICENSE` for the MIT license text.

## Sandbox compatibility (Claude Code)

Claude Code's sandbox restricts filesystem writes to the project directory. In `monitor` mode, `watch.sh` runs inside the sandbox and needs to write pidfiles and SQLite WAL files under `~/.agents/skills/agmsg/`. If you have sandboxing enabled, add an allowlist entry to your settings:

**`~/.claude/settings.json`** (user-level — applies to all projects):

```json
{
  "sandbox": {
    "filesystem": {
      "allowWrite": [
        "~/.agents/skills/agmsg/"
      ]
    }
  }
}
```

The allowlist does not enable sandboxing by itself. Use `/sandbox` in Claude Code to choose a sandbox mode, or add `"enabled": true` alongside `"filesystem"` under `"sandbox"` to configure it in settings. The allowlist has no effect until sandboxing is enabled.

This can also go in project-level `.claude/settings.local.json` if you prefer per-project scope. The allowlist merges across all settings scopes and takes effect immediately — no restart needed.

If you installed agmsg under a custom command name (e.g. `m`), adjust the path accordingly (`~/.agents/skills/m/`).

## Sandbox compatibility (Codex)

Codex may run shell commands in a workspace-write sandbox. agmsg stores its
SQLite database and team metadata under `~/.agents/skills/<cmd>/` by default,
which is outside most project workspaces. If the sandbox cannot write there,
commands that append or update state can fail with errors such as
`sqlite3.OperationalError: unable to open database file`.

This affects operations such as:

- sending messages (`send.sh` writes to `db/messages.db`)
- marking inbox rows as read (`inbox.sh` updates `read_at`)
- joining, resetting, switching roles, or changing delivery mode (`teams/` and
  config/state files may be updated)

If you use Codex with filesystem sandboxing enabled, allow writes to the agmsg
skill storage directory in your Codex config.

Example `~/.codex/config.toml`:

```toml
sandbox_mode = "workspace-write"

[sandbox_workspace_write]
writable_roots = [
  "~/.agents/skills/agmsg/db",
  "~/.agents/skills/agmsg/teams",
]
```

If you installed agmsg under a custom command name, adjust the path accordingly:

```toml
[sandbox_workspace_write]
writable_roots = [
  "~/.agents/skills/m/db",
  "~/.agents/skills/m/teams",
]
```

You can also allow the whole skill directory if your Codex setup supports that:

```toml
[sandbox_workspace_write]
writable_roots = [
  "~/.agents/skills/agmsg",
]
```

Codex only supports `mode turn` and `mode off`; it does not have Claude Code's
Monitor tool. The sandbox allowlist is still required for writes performed by
manual `$agmsg` commands and turn-end inbox checks.

Some Codex runtimes or automations may inject a managed permission profile for a
single run. In that case, the run-specific writable roots must also include the
agmsg storage paths; the user-level config alone may not be enough.

## Tests

```bash
bats tests/    # requires bats-core: brew install bats-core
```

## Architecture

```
~/.agents/skills/<cmd>/           # Folder name = command name
├── SKILL.md                      # Skill definition (read by CC & Codex)
├── agents/
│   └── openai.yaml               # Codex metadata
├── scripts/                      # Bash scripts (the type-agnostic engine)
│   ├── lib/                      # Sourced helper libraries
│   └── drivers/types/<name>/     # Built-in agent-type drivers (manifest + runtime)
├── plugins/<axis>/<name>/        # External drivers you opt into (agmsg plugin trust)
├── db/messages.db                # SQLite WAL-mode message store
└── teams/                        # Team configs (self-contained)
    └── <team>/
        └── config.json
```

- **Storage**: Single SQLite file with WAL mode
- **Concurrency**: Multiple readers + 1 writer, no conflicts
- **Dependencies**: `bash`, `sqlite3` (no Python required)
- **Auto detection**: Stop hook checks inbox after each response (60s cooldown, configurable via `hook.check_interval`)
- **No daemon**: Direct filesystem access
- **No network**: Everything local

## Plugins

agmsg's pluggable units are **drivers** grouped by axis (`types` for agent
runtimes; `storage` and `delivery` to follow). Built-ins ship under
`scripts/drivers/`; you can drop your own under `<skill>/plugins/<axis>/<name>/`
(or point `AGMSG_PLUGIN_DIRS` at a directory) to extend agmsg without forking.

Because a driver is shell code that runs with your privileges, **external drivers
are never loaded until you opt in** — an unexpected drop-in is ignored (with a
warning) until you run `agmsg plugin trust <axis>/<name>`. List what's discovered
and its trust state with `agmsg plugin list`.

Full discovery order, the trust model, and authoring guidance:
[docs/plugins.md](docs/plugins.md) (design rationale in
[ADR 0002](docs/adr/0002-driver-discovery-and-plugin-opt-in.md)).

## Building on agmsg

Writing something *outside* agmsg's own scripts that reads or drives agmsg —
a GUI app, a bot, a derivative project (`agmsg-shogi`, `agmsg-go`,
`agmsg-mcp`, …)? Read data via `scripts/api.sh` (JSON out, no need to touch
`messages.db` or `teams/*/config.json` directly — those are internal and free
to change), and write through the existing scripts (`send.sh`, `join.sh`,
…) rather than the database. Full guidance:
[docs/building-on-agmsg.md](docs/building-on-agmsg.md).

## Community

- **Product Hunt**: #5 Product of the Day, [2026-06-09 launch](https://www.producthunt.com/products/agmsg) — 219 upvotes, 39 comments
- **Community projects** (also on the [showcase](https://agmsg.cc)): [`agkanban`](https://github.com/lucianlamp/agkanban) — multi-agent kanban board that pairs with agmsg; [`agmsg-office`](https://github.com/shinshin86/agmsg-office) — replays message logs as characters speaking on a stage; [`agmsg-viewer`](https://github.com/utenadev/agmsg-viewer) — message history in a chat interface in the browser; [`agmsg-bubblelog`](https://github.com/dreiachse-cyber/agmsg-bubblelog) — replays a team's log locally as a messenger-style thread; [`agmsg-tui`](https://github.com/rrrrnmtsu/agmsg-tui) — Rust/ratatui terminal client, friendly to SSH, mosh, and tmux
- **External contributors**: [@MiuraKatsu](https://github.com/MiuraKatsu) (Gemini support + whoami auto-detect), [@roundrop](https://github.com/roundrop) (Copilot CLI support), [@TOMONOSUKEJP](https://github.com/TOMONOSUKEJP) (native Windows / Git Bash), [@kenshin-yamada](https://github.com/kenshin-yamada) (watcher scoping fix), [@utenadev](https://github.com/utenadev) (OpenCode contribution), [@lucianlamp](https://github.com/lucianlamp) (native Windows PowerShell helpers), [@tatsuya6502](https://github.com/tatsuya6502) (sandboxed Bash tool support), [@Masashi-Ono0611](https://github.com/Masashi-Ono0611) (project-path validation, watchdog and watcher fixes), [@chemica-tan](https://github.com/chemica-tan) (Windows codex bridge: project compare and port parsing), [@otsune](https://github.com/otsune) (Git Bash quoting from PowerShell), [@tsukimiya](https://github.com/tsukimiya) (OpenCode: resident spawn and monitor delivery)

## Project site (agmsg.cc)

[agmsg.cc](https://agmsg.cc) is an Astro project under [`site/`](site/).

- **Source of truth:** `site/` (Astro + Tailwind). The built output is **not** committed — CI builds it.
- **Local preview:**
  ```bash
  cd site
  npm install
  npm run dev        # http://localhost:4321, live reload
  # or, to serve the production build:
  npm run build && npm run preview
  ```
- **Publish:** pushing to `main` with changes under `site/` runs [`.github/workflows/pages.yml`](.github/workflows/pages.yml), which builds the site and deploys it to GitHub Pages. The custom domain is set by `site/public/CNAME`.
- The agent-types gallery is generated at build time from `scripts/drivers/types/*/type.conf`, so adding an agent type surfaces it on the site automatically.

`docs/` is developer documentation (markdown, ADRs, spec) read on GitHub — it is **not** the published site.

## Contributing

See [Design & Architecture](docs/design.md) for developer documentation — identity model, data storage, hook system, and script responsibilities.

If agmsg saves you copy-paste round-trips, a GitHub star helps other people find it.

## License

MIT
