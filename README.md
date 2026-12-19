English | [日本語](README.ja.md)

# orca-dev-ops

A repository that distributes, as a Claude Code and Codex plugin, the master-session
procedure for multi-device development with Orca (the Orca CLI). It assumes a
division of work: planning happens in the parent worktree, and implementation
is delegated to child worktrees running either Claude or Codex.

## Layout

| Path | Role |
| --- | --- |
| `skills/orca-dev-ops/SKILL.md` | The master-session procedure itself |
| `skills/progress-report/SKILL.md` | Coordinator progress report: on "進捗報告" or "progress report", one row per running child task with an estimated percentage |
| `skills/orca-init/SKILL.md` | Shared repository initialization procedure; Claude Code's `/orca-init` and Codex's `$orca-init` skill |
| `hooks/orca-role-context.sh` | SessionStart. Tells the session whether it is the master or a child |
| `hooks/orca-role-guard.sh` | PreToolUse. Blocks direct edits by the master and commits by children. The master's small-change limits also cover Bash: a visible write into a non-documentation file (`sed -i`, `>`, `tee`, `cp`/`mv`, `git apply`, interpreter code that opens a file for writing) is blocked; PostToolUse / PostToolUseFailure count what any other command added and report it when over the limits; Stop stops a turn that ends over the limits once per state |
| `hooks/orca-child-control.sh` | PostToolUse. Injects the control procedure after `orca worktree create` |
| `hooks/orca-coordinator-inbox.sh` | UserPromptSubmit. On each user prompt in the coordinator, peeks at its Run's mailbox (without marking anything read) and names unread orchestration messages, so a held or lost wake is handled in that turn |
| `hooks/orca-launch-gate.sh` | PreToolUse. Blocks a child agent launch (`terminal create --command`, `orca-terminal-create.sh`, `worker-start --agent`, `orca agent launch`, `worktree create --agent`) until the user answered the Agent, Model, and Effort questions in this session (Claude and Codex) |
| `hooks/orca-lib.sh` | Shared functions for role detection and the settings loader |
| `scripts/orca-init.sh` | Script that installs the worktree rules and the Codex launch gate |
| `scripts/orca-terminal-create.sh` | Creates the child's agent terminal, runs the running development plugins' `agent.launch.before` hooks on the command (which `terminal create` skips), waits through the `terminal create` handle timeout instead of recreating, and reports duplicate agent terminals |
| `scripts/orca-run.sh` | `ensure`: binds the coordinator's own Orca terminal to a Run (reuses the bound one or creates one) and prints its ID; Orca then wakes that terminal when a worker reports |
| `scripts/orca-task-create.sh` | Creates a task as the calling coordinator terminal and prints the task ID only, read from `.result.taskId` (or `.result.task.id` on older Orca); any other receipt is an error |
| `scripts/orca-worker-start.sh` | Starts a dispatched worker on a child terminal once the task ID is confirmed in the Run and the agent header is on screen, retrying once on the start-up race; a start without a dispatch ID is an error |
| `scripts/orca-progress.sh` | Read-only progress snapshot for the progress report: each unfinished task of the Run with its screen tail, worktree diff size, `TASKS.md` checklist, and unread messages (peek), plus worktrees with no unfinished task |
| `scripts/orca-heavy.sh` | Runs a heavy command (test suite, build) in one of a few slots shared by the repository's worktrees; the slot count follows the machine's cores and memory, it also waits while the load or memory pressure is high, and stops a command that runs past its time limit or uses no CPU for minutes (exit 124) |
| `scripts/orca-config.sh` | Prints the effective repository settings (`.orca-dev-ops.json`) and reports validation errors |
| `scripts/orca-usage.sh` | Sums a child worktree's token usage from the local Claude and Codex transcripts |
| `docs/config.md` | Reference for the repository settings file |
| `schemas/orca-dev-ops.schema.json` | JSON Schema of the repository settings file, for editor completion and checks (`$schema`) |
| `templates/worktree-rules.md` | The generic rules block that gets installed |
| `templates/child-settings.json` | Settings passed to child Claude sessions with `--settings`; turns off Claude Code push notifications for them |

The hooks are launched through `${CLAUDE_PLUGIN_ROOT}` and resolve
`orca-lib.sh` relative to their own location. No entries in
`~/.claude/settings.json` are needed.
For Codex, this plugin installs the launch gate into each repository through
the initialization procedure below.

## Installation

In Claude Code, install from the
[5umm3r/cccx-plugins](https://github.com/5umm3r/cccx-plugins) marketplace:

```
/plugin marketplace add 5umm3r/cccx-plugins
/plugin install orca-dev-ops@cccx-plugins
```

In Codex, install the `orca-dev-ops` plugin using its plugin manager. The
package's `.codex-plugin/plugin.json` exposes every skill under `skills/`.

## Applying to a repository

In a session for the target repository, invoke:

| Agent | Invocation |
| --- | --- |
| Claude Code | `/orca-init` |
| Codex | `$orca-init`, or select `orca-init` through `/skills` |

In Codex, type `$` and select the plugin's `orca-init` skill if the picker
shows a qualified name. After installing or updating the plugin, start a
new session if the skill is not listed.

Both entry points follow [the same procedure](skills/orca-init/SKILL.md).
It resolves the plugin root from the loaded skill's actual path and passes
the target repository explicitly to `scripts/orca-init.sh`. Codex does not
need `CLAUDE_PLUGIN_ROOT` or a fixed plugin cache path.

Initialization installs the generic rules block
for child worktrees in `.claude/CLAUDE.md` and links `AGENTS.md` to it.

- If the file does not exist: it is created.
- If a marker block exists: only the inside of the block is replaced (for
  redistribution when the plugin is updated).
- If the file exists without markers: the diff is shown and confirmation for
  `--apply` is requested.

It also installs the launch gate for Codex coordinators: copies of
`orca-launch-gate.sh` and `orca-lib.sh` in `.codex/hooks/` (refreshed on every
run) and a `PreToolUse` `Bash` entry in `.codex/hooks.json`. A missing
`hooks.json` is created; an existing one without the entry needs `--apply` and
keeps its other hooks; malformed JSON is reported and left unchanged. Codex
asks the user once to trust new or changed hooks at its next start.

When the main checkout has no `.orca-dev-ops.json`, it creates one with every
default setting (see "Settings"); `--no-settings` skips this. An existing
settings file is validated and reported, including keys a newer plugin added; it
changes only with `--settings=add` (add the missing keys) or `--settings=reset`
(restore the defaults, keeping a `.bak` backup).

Only the generic block is installed. Repository-specific rules, such as the
list of files that must not be edited in parallel or the verification
commands, are added by hand outside the markers.

## Settings

A repository can place an optional `.orca-dev-ops.json` at its top level to
choose the workflow mode (`worktree`: children implement in task worktrees,
the default; `direct`: the coordinator implements in the main checkout
without edit limits and commits directly on the base ref, with no child
worktrees; `auto`: the coordinator chooses per task, with no edit limits in
the main checkout while no task worktree exists and a `Direct-Reason:`
commit trailer asked for when a turn ends over them; the routing criteria
are in the skill's "Choosing where a task runs"), the launch mode (`ask`: questions before every launch, the default;
`semi-auto`: a fixed agent, model, and effort without questions, plus one
`Model` question before an optional escalate tier or an optional top tier
above it; `auto`: the same without any question, the coordinator choosing the
tier), the worktree and
small-change limits. It is read from the main
checkout only, and an invalid file is ignored with a warning. The `monitor`
section of earlier versions is ignored since 1.12.0 (still accepted, with a
deprecation warning); remove it. Without it,
behavior is unchanged. Initialization creates it with every default; the
written values stay as they are when a later plugin version changes a
default. Its first key, `$schema`, points editors at
[schemas/orca-dev-ops.schema.json](schemas/orca-dev-ops.schema.json) for
completion and descriptions. After upgrading the plugin, rerun `/orca-init`
in each repository; an older plugin treats a file with `workflow` or
`$schema` as invalid. See [docs/config.md](docs/config.md);
`scripts/orca-config.sh show` prints the effective settings.

## Prerequisites

- The `orca` CLI is on the `PATH`.
- `jq` is available.
- A Claude coordinator runs with the Claude Code setting
  `promptSuggestionEnabled: false`: Orca reads the prompt-suggestion ghost
  text as a draft, which holds the coordinator's wake for up to 10 minutes.

What is Orca: Orca is the multi-agent app that manages worktrees and agent
terminals; this plugin drives its `orca` CLI. The skill was verified with
Orca 1.4.206 and 1.4.209, and the coordinator's wake on Orca 1.4.246 (see
"Known constraints" in `skills/orca-dev-ops/SKILL.md`).

## Upgrading

When a plugin update changes the worktree-rules template or the hooks, run
initialization again in every repository that uses it (`/orca-init` in
Claude Code, `$orca-init` in Codex). Only the marker block and
the Codex hook copies are replaced; content outside the markers and other
Codex hooks are kept.

## How it behaves

- The hooks act only in repositories whose `.claude/CLAUDE.md` or `AGENTS.md`
  has the marker block; repositories without it are not restricted. Inside
  that scope, when the role cannot be determined, write operations are
  blocked (fail closed).
- The integration target (integration ref) is the value returned by
  `scripts/orca-base-ref.sh` (Orca's base ref, or the remote HEAD if there is
  none). If it cannot be determined, set it with `orca repo set-base-ref`.
- Children are started as dispatched workers through
  `orca orchestration worker-start --terminal`. Fixes for review findings are
  handed over as a new Dispatch.
- The coordinator's own Orca terminal owns the Run (`scripts/orca-run.sh
  ensure`). After starting a child it ends its turn; when a worker reports,
  Orca types the `check` command into the coordinator's terminal and submits
  it, and the coordinator handles every message and ends its turn again.
  Every message wakes the coordinator, so children send no routine `status`:
  the rules confirmation and the verification output go in the `worker_done`
  body, and a Dispatch normally wakes the coordinator once (plus once per
  `ask`). If a wake is held or lost, the inbox hook names the unread messages
  on the user's next prompt.
- Child Claude sessions are launched with `templates/child-settings.json`
  (`--settings`), so only the coordinator sends push notifications. Orca app
  notifications are not affected.
- In launch mode `ask` (the default, see "Settings"), before every child launch, the coordinator asks the user one question each
  about the child's agent, model, and effort (headers `Agent`, `Model`,
  `Effort`). The launch gate reads the session transcript and blocks the launch
  until those answers exist after the last successful launch; a failed launch
  can be retried without asking again. In `semi-auto` and `auto` the gate
  allows only the configured values (and the escalate and top tiers: after an
  answered `Model` question in `semi-auto`, without one in `auto`). It applies to
  Claude and, through repository initialization, to Codex coordinators.
- Apart from the launch gate, Claude hooks do not apply to Codex agents. The
  sandbox flags and the rules in `AGENTS.md` are the only guards for Codex
  child agents.
- Before starting the first child, trust each repository once in both Claude
  and Codex. Do not place repositories under `/tmp` or `$TMPDIR` (they are
  writable even from the Codex sandbox).

## Progress report

In the coordinator session, say "進捗報告" (or "progress report") while
children work. The `progress-report` skill runs `scripts/orca-progress.sh`,
which only reads (no terminal input, no `status` request, no message marked
read), and answers with one table row per child task: an estimated
percentage, what it is doing now, and its diff size. The percentage is an
estimate from the screen and the worktree (and the `TASKS.md` checklist when
there is one), not a measurement. In workflow mode `direct` there are no
child tasks to report.

## Heavy commands

Parallel children running test suites or builds at once can make the Mac
unresponsive. Wrap such commands as `sh "<plugin root>/scripts/orca-heavy.sh"
run -- <command>`: at most a few run at once across the repository's
worktrees (by default computed per machine, 12 cores and 32 GB giving 2), and
a start also waits while the load average or memory pressure is high. List
the repository's heavy commands in `heavy.commands` of `.orca-dev-ops.json`
so the role guard makes Claude children use the wrapper; each machine can
override the numbers in `~/.config/orca-dev-ops/heavy.json`. See `heavy` in
[docs/config.md](docs/config.md).

## Running the tests

```sh
for t in tests/*.test.sh; do sh "$t"; done
```

## License

MIT. See [LICENSE](LICENSE).
