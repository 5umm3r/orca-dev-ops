---
name: orca-dev-ops
description: Master-session procedure for multi-device development through Orca (Claude and Codex task worktrees). Use when acting as the master/coordinator session - planning a task with the user, choosing claude or codex, starting a task worktree, controlling the child, final review, committing, merging into the base ref, or cleaning up worktrees. Not for child worktree agents; they follow the repository's "Orca worktree rules" in CLAUDE.md/AGENTS.md.
---

# Orca dev ops (master session)

This skill holds only this plugin's own rules and judgment criteria. For Orca
command syntax, flags, and behavior, read the official guide (below) and
`orca skills get orchestration` / `orca skills get orca-cli`; do not expect
this file to restate them.

## Official guide

Before the first Orca state-changing command in a session, read the relevant
sections of the Orca guide for the running version (`orca --version` or
`$ORCA_APP_VERSION`): `orca skills get orchestration --full` for coordination
flows, `orca skills get orca-cli` for worktree/terminal/repo commands. Read
only the sections the task needs (the full orchestration guide is about
42 KB). Do not re-read the same version's guide again in the same session.

## Division of work

| Step | Who | How |
|---|---|---|
| Plan with the user | master | Hearing, spec, file scope, acceptance tests |
| Choose agent (claude or codex), model, and effort | user | Launch mode `ask` (default): asked every time after plan approval, one question each with header `Agent`, `Model`, `Effort`; values the user already named, else the settings' `launch` values, are the "(Recommended)" option; the launch gate hook blocks a launch without the answers. Launch mode `semi-auto`: the user chose them once in `.orca-dev-ops.json`; no questions, and the gate allows only those values (see "Repository settings"). With `launch.escalate` set, the user also answers one `Model` question, asked only when the task meets an escalation criterion (see "Model selection guidance"); with `launch.top` also set, the same question offers the top tier first when a stricter top criterion holds. Launch mode `auto`: the same configured values and no questions at all; with `launch.escalate` (and `launch.top`) set, the coordinator itself picks the default, the escalate, or the top tier by the criteria |
| Implement and test | child worktree | Started per "Starting a child" below, changes left uncommitted |
| Control the child | master only | See "Communication and state"; never hand approval or follow-ups to the user |
| Final review | master | See "Review, integration, cleanup" |
| Commit, rebase, merge, push | master | Against the base ref (see Invariants) |
| Clean up | master | See "Review, integration, cleanup" |

This table is workflow mode `worktree`, the default. In workflow mode
`direct` (`workflow.mode` in `.orca-dev-ops.json`, see "Repository
settings"), the master plans with the user, implements and tests in its own
main checkout, runs the repository's required verification, commits directly
on the base ref, and pushes; no child worktree is created, so choosing an
agent, implementing in a child, and controlling the child do not apply. In
workflow mode `auto`, the master chooses per task: implement in its own main
checkout (itself or through subagents) as in `direct`, or start a child
worktree as in this table; state the choice and its reason per task in the
plan you show the user (see "Choosing where a task runs").

The `orca-dev-ops` plugin ships these hooks and they enforce this for Claude sessions:
- `orca-role-context.sh` (SessionStart) tells each session whether it is master or child.
- `orca-role-guard.sh` (PreToolUse; also PostToolUse, PostToolUseFailure, and Stop for the master's Bash limits) applies only inside a checkout that opted
  into these rules (the `orca-worktree-rules` marker, see "Repository
  setup"); outside that scope it does nothing. Role comes from `orca worktree
  current --json` with a git fallback; if the checkout is in scope but the
  role can't be determined, it blocks edits and mutating commands rather than
  guessing. In the master checkout it limits direct Write/Edit to the "Small
  changes" limits below and applies them to Bash too (see "Small changes"), blocks `orca worktree create` at the "Limits"
  worktree count (and when the count cannot be determined), and blocks
  editing child worktrees and raw `git worktree add/remove`. In workflow mode
  `direct` it allows any Write/Edit/NotebookEdit and Bash write of any size in the master's
  own main checkout and blocks every `orca worktree create` (before counting);
  editing linked worktrees and raw `git worktree add/remove` stay blocked, and
  it does not check commits. In workflow mode `auto` it applies the `worktree`
  limits while a task worktree of the repository exists (or `orca worktree
  list` cannot give the count), and lifts them in the master's own main
  checkout while none exists: nothing over the limits is denied or reported
  then, and a turn that ends over them is stopped once per state to ask for a
  `Direct-Reason:` commit trailer (see "Small changes"); `orca worktree create`
  is limited by `limits.maxWorktrees` as in `worktree`. In both roles it
  blocks `orca orchestration` calls with the Orca attestation variables
  removed or reassigned (every call runs as the calling terminal). In child
  sessions it blocks editing `.orca-dev-ops.json`, commit/push/merge/rebase
  (a linked worktree not named `cc-*`/`cx-*`, such as an Orca bot's worker,
  may commit its own branch and push it as `git push [-u] <remote> HEAD`,
  never the base branch, never with force),
  worktree create/rm/set, `orca terminal` create/close/send/split, most
  `orca orchestration` verbs (only `ask`/`send`/`check`/`reply` and the
  read-only ones are allowed), `scripts/orca-task-create.sh` (task-create is
  master-only), edits outside the own worktree, and a set of
  destructive/external commands (`git reset --hard`, `rm -r`/`-f` outside the
  worktree, publish/deploy commands, etc.) — see `hooks/orca-role-guard.sh`
  and `hooks/orca-lib.sh` for the exact lists; path handling covers spaces,
  relative paths, `~`, symlinks, and line continuations. Best effort, not a
  sandbox, and Claude sessions only — Codex is limited by its own sandbox
  flags and AGENTS.md, not this hook.
- `orca-child-control.sh` (PostToolUse) injects a short reminder after the commands that start a child (`orca worktree create`, `orca orchestration worker-start`).
- `orca-coordinator-inbox.sh` (UserPromptSubmit, master only) peeks (`orca orchestration check --run <id> --peek`, which marks nothing read) at the Run bound to this terminal on every user prompt except Orca's own wake text; when unread messages exist it adds one line naming their count, types, and the Dispatch IDs of `worker_done`, `question`, and `escalation` messages, so a held or lost wake is handled in that turn. It never blocks a prompt and stays silent on any Orca error.
- `orca-launch-gate.sh` (PreToolUse, Bash) gates a child agent launch (`orca terminal create --command` running `claude` or `codex`, or `orca orchestration worker-start --agent` without `--terminal`, any `orca agent launch`, or `orca worktree create --agent`; `scripts/orca-terminal-create.sh --command` invocations, with the script as any word of the command (run directly, through a shell with options, `.`/`source`, or another wrapper), are gated the same way, and so are launches behind `env -u VAR`/`env VAR=...`, and launches inside `sh -c` strings). In launch mode `ask` (the default) it blocks the launch until this session's transcript holds answered questions with header `Agent`, `Model`, and `Effort` after the last successful launch; a failed launch does not reset that, so its retry needs no new question, and a missing or unrecognized transcript is denied. In launch modes `semi-auto` and `auto` it reads no transcript for the default tier and allows the launch only when its agent, model, and effort equal the configured `launch` values (Claude `--model`/`--effort`; Codex `-m`/`--model` and `-c model_reasoning_effort=`; worker-start `--agent`/`--model`/`--effort`); with `launch.escalate` set, the `launch.agent` with the escalate model and effort is allowed as well, and with `launch.top` also set, the `launch.agent` with the top model and effort as a third tier: either in `auto` without reading the transcript, in `semi-auto` only after an answered `Model` question since the last successful launch (one question covers both tiers; the deny message lists every tier and its flags). Anything else, including a value the command leaves out, is denied. It covers Codex coordinators too: `orca-init` installs it into the repository's `.codex/hooks.json` (see "Repository setup").
Apart from the launch gate, Codex sessions are not covered by these hooks; the Codex sandbox (`-s workspace-write`, see "Starting a child") limits their writes to the worktree, and the repository's AGENTS.md rules and the task prompt must state the same limits.

## Repository setup

A repository joins this workflow only once its own "Orca worktree rules" are in
place; the plugin hooks guard Claude sessions, but the child agents still read
those rules, and Codex children have nothing else. Use the `orca-init` skill
in the target repository: Claude Code's `/orca-init`, or Codex's `$orca-init`
(also selectable through `/skills`). Read [the shared initialization
procedure](../orca-init/SKILL.md), resolved relative to this file, before
running it. That skill resolves the installed plugin root and passes an
explicit repository path to `scripts/orca-init.sh` to install the generic
block into `.claude/CLAUDE.md` (and link `AGENTS.md` to it).
Initialization is idempotent: it replaces the marked block on
later plugin upgrades and leaves everything outside the markers untouched.
Repository-specific rules - the no-parallel-edit file list and the verification
commands - go outside the markers by hand. This installed block is also what
`orca-role-guard.sh` and `orca-role-context.sh` look for (the
`orca-worktree-rules` marker) to decide a checkout is in scope; without it,
the hooks do nothing there.

The initialization script also installs the launch gate
for Codex coordinators into the repository: copies of `orca-launch-gate.sh`
and `orca-lib.sh` in `.codex/hooks/` (refreshed on every run; do not edit
them) and a `PreToolUse` `Bash` entry in `.codex/hooks.json` that runs the gate
from the checkout's top level. An existing `.codex/hooks.json` without the
entry needs confirmation (`--apply`) and keeps its other hooks. Codex asks the
user once to trust new or changed hooks at its next start; until then the gate
does not run there.

Initialization also creates `.orca-dev-ops.json` in the main checkout when it is
missing, with every key that has a default (see "Repository settings"; no
`--apply` needed, `--no-settings` skips it). An existing file is validated and
its missing keys reported; the user chooses whether to add them
(`--settings=add`) or reset the file to the defaults (`--settings=reset`, with a
`.bak` backup).

## Repository settings

A repository can tune this workflow with an optional `.orca-dev-ops.json` at
its top level (full reference: `docs/config.md` in the plugin): `$schema`
(any non-empty string, only for editors; initialization writes the plugin's
`schemas/orca-dev-ops.schema.json` URL), `workflow` (`mode` `worktree`,
`direct`, or `auto`), `launch`
(mode `ask`, `semi-auto`, or `auto`, plus `agent`, `model`, `effort`, and in
`semi-auto` or `auto` an optional `escalate` with `model` and `effort`, and,
only together with `escalate`, an optional `top` of the same shape), `limits`
(`maxWorktrees`, `smallChangeFiles`, `smallChangeLines`). Without the file,
the built-in defaults apply, which are the behavior this skill describes
(workflow mode `worktree`, launch mode `ask`, 3 worktrees, 2 files and 20
lines); initialization writes
exactly these values when it creates the file, and they stay as written when
a later plugin version changes a default. `workflow.mode` `direct` means the
master implements in the main checkout with no edit limits and commits
directly on the base ref (see "Small changes"); `launch` and `limits` stay
valid with it, for switching back. `workflow.mode` `auto` means the master
chooses per task between implementing in the main checkout (limits lifted
while no task worktree exists) and child worktrees (see "Small changes").
Before switching to `direct`, integrate
and remove the existing task worktrees. The hooks and scripts read it from
the main checkout only, never from a child worktree. An invalid file is
ignored as a whole (defaults, launch mode `ask`) with a warning in the session
context and in every deny. A deprecated section of an earlier version is
still accepted, so an existing file stays valid, but ignored and reported
through the same warning (see `docs/config.md`); tell the user to remove it.

Once per session, before the first launch, run the plugin's
`scripts/orca-config.sh show` (resolved the same way as `orca-base-ref.sh` in
"Invariants") in the repository: it prints the effective settings, and stderr
names the source file and any validation error (exit 3 when invalid). Report
an invalid file to the user. The settings belong to the user: never edit
`.orca-dev-ops.json` to get past a limit or the launch gate, change
`workflow.mode` or any other key only when the user asks for it, and never add
keys for the invariants below (approval, sandbox, and network flags,
`--dangerously-skip-permissions`, trust prompts, the base ref, fast-forward
integration, `--force`); the loader rejects unknown keys. The session-start
context is written once and does not follow a later change: after a switch of
`workflow.mode` (or any other change), run `scripts/orca-config.sh show` again
and follow the mode it prints.

## Invariants

- The base ref is whatever the plugin's `scripts/orca-base-ref.sh <repo>`
  prints — in Claude, `sh "${CLAUDE_PLUGIN_ROOT}/scripts/orca-base-ref.sh"
  <repo>`; in other agents, resolve the plugin root as `../..` from the
  directory containing this loaded `SKILL.md`, then use that root's
  `scripts/orca-base-ref.sh` (it is not on `PATH`). Expand catalog root
  aliases before resolving the path; do not guess a cache version.
  Never assume a branch name, never guess `master`/`main`. If it fails, stop
  and ask before creating a branch or integrating.
- Only the master session merges into the base ref; a task branch advances it
  only by fast-forward.
- One task = one worktree = one branch, created from the base ref, always
  through the orca CLI.
- The master session does not implement or read full agent logs.
- Workflow mode `direct` replaces the two rules above: the master implements
  in its own main checkout and commits directly on the base ref (see "Small
  changes"); no task worktree or task branch is created. The other
  invariants still hold.
- Workflow mode `auto`: the two rules above hold for the tasks you give a
  child worktree; for the tasks you implement in the main checkout, the
  `direct` rule applies.

## Limits

- At most `limits.maxWorktrees` task worktrees at once (default 3). Do not
  start another while at the limit; the guard blocks `orca worktree create`
  at the limit, and also when `orca worktree list` cannot give the count.
- Remove a worktree promptly once the removal conditions in "Review,
  integration, cleanup" hold.
- Workflow mode `direct`: no task worktrees at all; the guard blocks every
  `orca worktree create` and names `workflow.mode`. Do not work around it;
  only the user switches the mode back to `worktree`.
- Workflow mode `auto`: the same limit as `worktree`.

## Choosing where a task runs (workflow mode auto)

In workflow mode `auto` the coordinator decides, per task and without asking
the user, where the task runs. Take the first route whose criterion holds:

| Route | Where | Criteria |
|---|---|---|
| S | A read-only investigation subagent | (s1) The cause or the scope is unknown. S is never the final route: when the findings come back, choose again from this table. |
| W | A child task worktree ("Starting a child") | (w1) The non-documentation change is expected to exceed `limits.smallChangeFiles` or `limits.smallChangeLines`. (w2) A long, multi-step verification loop or more than about 30 minutes of work is expected. (w3) The change alters the meaning of a safety mechanism (hooks, the launch gate, the guard), so implementation and review should be separate. (w4) The coordinator must keep working on something else while this task runs. |
| P | Parallel subagents editing the main checkout | (p1) Two or more independent pieces of work whose files do not overlap. |
| D | The coordinator itself, in the main checkout | (d1) None of the above. |

- Record the route in the plan you show the user, one line per task:
  `route:<W|S|P|D> reason:(<letter>)`, for example `route:W reason:(w1)`.
  For W, put it in the worktree `--comment` too, next to the `tier:` entry.
- While a task worktree exists, D and P stay within the limits in "Small
  changes" (the guard enforces them). Commit or set aside direct change
  before starting a child over it.
- When D or P work grows past the limits, move it to a child worktree with
  the procedure in "Small changes" (`git stash push --include-untracked` or
  a diff file outside the checkout), unless the change is
  mechanical or nearly finished (a rename, generated files, or less work
  left than a handoff costs); then finish it directly and give its commit the
  `Direct-Reason:` trailer.
- P: give each subagent the files it may touch and the verification
  commands, and require the verification output in its report. Each
  subagent must leave its changes uncommitted and run no git command that
  changes the index, HEAD, the stash, or files outside its own (no `git
  stash`, `git checkout --`, `git add -A`, `git commit`), and runs heavy
  commands (test suites, builds) only through `orca-heavy.sh run --`; the
  full suite is the coordinator's. Do not trust
  the summary: read `git diff` yourself and rerun the verification before
  committing.
- Subagent models follow "Model selection guidance": Haiku for
  investigation, Sonnet for implementation.

## Starting a child

The coordinator's own Orca terminal owns its Run, and Orca wakes that
terminal when a worker reports (see "Communication and state"). Once per
session, before the first child, run the plugin's `scripts/orca-run.sh
ensure` (resolved the same way as `orca-base-ref.sh` in "Invariants") inside
the coordinator's own Orca terminal: it reuses the Run bound to this terminal
(`run-current`) or creates one (`run-create`, objective `<repository>
coordinator`; `--objective <text>` to change it) and prints
`{"run": "<run_id>"}`. Exit 3: not inside an Orca terminal
(`ORCA_TERMINAL_HANDLE` is empty); 1: an Orca error, receipt on stderr.
Every coordinator call runs as this terminal with the Orca environment
unchanged: never pass `--from` and never remove or reassign the attestation
variables (the role guard blocks that).

Prefer `orca orchestration worker-start --agent ... --model ... --effort ...`
when it can express the agent, model, effort, base ref, and the required
permission settings below in one call. On Orca 1.4.206 it cannot pass the
Claude `--dangerously-skip-permissions` flag or the Codex `-a never
-s workspace-write --add-dir ... -c sandbox_workspace_write.network_access=true`
flags, so the compatible path — not a deprecated fallback, the supported route
for these agents — is: `orca worktree create` -> the plugin's
`scripts/orca-terminal-create.sh` with the full agent command (resolved the
same way as `orca-base-ref.sh` in "Invariants") -> wait for `tui-idle` ->
`orca-task-create.sh` + `orca-worker-start.sh --terminal <handle>
--worktree <sel>`.

Orca runs plugin `agent.launch.before` hooks (for example the Orca Tasks
panel's checklist and next-step instructions) only for `orca agent launch` and
tab launches, and Orca 1.4.265's `orca agent launch` and `worker-start --agent`
still cannot carry the required flags (no per-launch arguments; Orca's
full-access preset gives Codex `--dangerously-bypass-approvals-and-sandbox`,
not `-a never -s workspace-write`). So `orca-terminal-create.sh` runs those
hooks itself before the create: each running development plugin that lists
the hook, through `orca plugin dev hook`, and launches the result (its env as
an `env NAME='value'` prefix) only when every word of the given command is
still a word of it, in the same order (`--settings <file>` may become inline
JSON with the file's entries). Otherwise it launches the command as given and says why on stderr;
a missing hook is not a launch failure. Installed plugins that are not
development plugins cannot be run this way and are named on stderr. Pass the
command exactly as below; never add the hook's flags or env by hand.

`orca terminal create` into a worktree created moments earlier can fail with
`Timed out waiting for terminal handle after creation` although the agent
starts minutes later. That is not a failure, and never recreate the terminal
by hand: that opens a second agent session in the same task. The script waits
for the terminal (default 180 s), recreates at most once and only when
nothing appeared, and checks for duplicates. Exit 0: one agent terminal, its
handle on stdout (use it for `wait` and `worker-start --terminal`); 3: nothing
appeared after one recreate (stop and report); 4: two or more agent terminals,
all handles on stdout (keep one, close the others that have received no
Dispatch with `orca terminal close --terminal <handle>`, then continue with
the remaining one); 5: a terminal exists but shows no agent header (do not
recreate; stop and report); 1: another failure. The script can run up to
twice `--timeout` plus the create calls (about 6+ minutes by default), longer
than a default tool-call timeout: run it with a tool timeout above that
(Claude Code Bash: `timeout` 600000 ms), or in the background and read its
output when it exits; never start another create while it runs.

`tui-idle` can return before Orca recognizes the agent. Before
`worker-start`, confirm with `orca terminal read --terminal <handle>` that the
agent header (e.g. `Opus 5.5 with high effort`) is on screen. If
`worker-start` still fails with "not a recognized agent", wait a few seconds
and retry once with the same task ID; never re-run `task-create`. If the retry
also fails, stop and report. The plugin's `scripts/orca-worker-start.sh`
(resolved the same way as `orca-base-ref.sh` in "Invariants") does the header
check and the single retry in one step (on a reused terminal whose header has
scrolled off, Orca's `agentIdentity` in `terminal list` counts as the header):
exit 0 started, 3 no header (not called), 4 failed twice, 5 `--task` is not a `task_...` ID or not listed in
the Run's `task-list` (not called), 6 `worker-start` returned ok without a
dispatch ID (not a start), 1 other failure (also a failing `task-list`).
`orca-task-create.sh` (exit 0 with the task ID alone on stdout, 1 failed or
no valid task ID, 64 usage) reads the ID from `.result.taskId` (the concise
view of Orca 1.4.246), falling back to `.result.task.id` (older Orca) and
nowhere else; never extract it with a recursive `..` search, which finds the
request ID first.

Never pipe the output of a start command (`orca-task-create.sh`,
`orca-worker-start.sh`, `orca-terminal-create.sh`, `task-create`,
`worker-start`) into `tail` or `head`: that hides the error and the exit
code. Save it to a file and check the exit code. Before reporting that a
child started, confirm that the dispatch ID was obtained and that the task
moved past `ready` (`worker-show` or `task-list`); the model name in the
child's screen header is not proof.

```sh
sh "${CLAUDE_PLUGIN_ROOT}/scripts/orca-run.sh" ensure   # once per session, in the coordinator's own terminal: {"run": "<run_id>"}
orca worktree create --name cc-<topic> --base-branch <base ref> \
  --comment "agent:claude model:<model> effort:<grade> scope:<files>" --json
sh "${CLAUDE_PLUGIN_ROOT}/scripts/orca-terminal-create.sh" --worktree name:cc-<topic> --title agent \
  --command "claude --dangerously-skip-permissions --settings '${CLAUDE_PLUGIN_ROOT}/templates/child-settings.json' --model <model> --effort <level>"
orca terminal wait --terminal <handle> --for tui-idle --timeout-ms 120000
sh "${CLAUDE_PLUGIN_ROOT}/scripts/orca-task-create.sh" --run <run_id> --title "<topic>" \
  --spec "Read <absolute prompt-file path> and execute it." > <scratch>/task_id   # stdout is the task ID; check the exit code
sh "${CLAUDE_PLUGIN_ROOT}/scripts/orca-worker-start.sh" --run <run_id> --task "$(cat <scratch>/task_id)" \
  --terminal <handle> --worktree name:cc-<topic> > <scratch>/start.json   # check the exit code and the dispatch ID
```

The `--settings` file turns off Claude Code push notifications for the child
only; it is required on every Claude child launch or restart like the other
flags. Orca app notifications (banners/sounds) are not covered, because Orca
1.4.232 has no CLI to mute a worktree. Codex children need nothing (Codex
sends no push notification here).

For Codex, the script works the same way with `--command "codex -a never -s workspace-write --add-dir
<worktree git dir> -c sandbox_workspace_write.network_access=true -m <model>
-c model_reasoning_effort=<level>"`, where `<worktree git dir>` is
`git -C <worktree> rev-parse --absolute-git-dir` (the per-worktree
`.git/worktrees/<name>`, not the common `.git`).

Heavy commands (test suites, builds) share a few slots per repository on this
machine through the plugin's `scripts/orca-heavy.sh run -- <command>` (see
`heavy` in `docs/config.md`; the slot count follows each machine's cores and
memory). For every child:

- In the Dispatch prompt, name the repository's heavy commands (its
  `heavy.commands`, or its verification suite when unset) and tell the child
  to run them only as `sh "<absolute plugin root>/scripts/orca-heavy.sh" run
  -- <command>`, with the resolved absolute path. The role guard denies an
  unwrapped listed command in a Claude child; a Codex child follows the
  prompt and the worktree rules only.
- For Codex, before the launch run `mkdir -p "$(git rev-parse
  --path-format=absolute --git-common-dir)/orca-heavy"` and add `--add-dir
  <that directory>` after the worktree git dir's `--add-dir`: it is the only
  extra writable directory this workflow adds, and without it the wrapper
  runs without a slot.
- A child waiting for a slot or for the load gets `orca-heavy: waiting ...`
  in its command output; that is expected, not a stall.
  `sh "<plugin root>/scripts/orca-heavy.sh" status` (and the progress
  report) shows the slots, holders, and waiters.

- First launch in a repository the agent has not trusted blocks at stage
  `agent_readiness`, and Codex may separately show an update prompt; never
  accept either on the coordinator's own initiative (see "Known
  constraints").
- Never change approval policy, sandbox, network, extra writable dirs, or hook
  enablement to shorten a launch command; the flags above are required for
  every launch or restart of that agent, not optional defaults.
- Model/effort: check available values (`claude --help`; `codex debug models`
  for slugs and `supported_reasoning_levels`). Never derive a model ID from a
  display name. Check the grade -> effort mapping below against the chosen
  model; if the requested value is invalid for that model, stop and ask —
  never substitute silently.
- Launch mode `ask` (the default, and whenever the settings file is missing
  or invalid): always ask for the agent, model, and effort after plan
  approval, before every launch, even when the user already named them: one
  question each with header `Agent`, `Model`, and `Effort` (AskUserQuestion
  in Claude, `request_user_input` in Codex; the async
  `request_user_input_async` has no header, so start each title with
  `[Agent]`, `[Model]`, `[Effort]`). Put the recommended option first with a
  label ending in "(Recommended)"; values the user already named are that
  option, otherwise the settings' `launch.agent`/`model`/`effort` when set.
  Never infer or pick the values yourself. The launch gate hook blocks a
  launch until these answers exist in this session after the last successful
  launch; retrying a failed launch needs no new question.
- Launch mode `semi-auto`: do not ask; launch with exactly the configured
  `launch.agent`, `launch.model`, and `launch.effort` (the effort mapping
  below does not apply; the value is passed as is). The gate denies any other
  value. If the task needs different values, ask the user (with the questions
  above) and have them change the settings; do not work around the gate.
  With `launch.escalate` set, a task that meets an escalation criterion (see
  "Model selection guidance") gets one question with header `Model`: the
  escalate model first, labeled "(Recommended)", then the default model. Launch
  with the model the user answered, with the configured `launch.escalate`
  values for the escalate model; never raise the model without the answer. A
  task that meets no criterion launches with the default values and no
  question. With `launch.top` also set and a task that meets a top criterion
  (e)-(g), the same one `Model` question lists the top model first, labeled
  "(Recommended)", then the escalate model, then the default model; launch
  with the configured `launch.top` values when the user answers the top model.
  When only (a)-(d) holds, the question stays as above. Without `launch.top`,
  nothing changes.
- Launch mode `auto`: do not ask; launch with exactly the configured
  `launch.agent`, `launch.model`, and `launch.effort`, or, with
  `launch.escalate` set and a task that meets an escalation criterion (see
  "Model selection guidance"), with `launch.agent` and the configured
  `launch.escalate` model and effort, or, with `launch.top` also set and a
  task that meets a top criterion (e)-(g), with `launch.agent` and the
  configured `launch.top` model and effort. The coordinator decides the tier;
  the values are passed as is, and the gate denies any other value. Record the
  decision in the worktree `--comment` (`tier:top reason:(<criterion
  letter>)`, `tier:escalate reason:(<criterion letter>)`, e.g.
  `tier:escalate reason:(b)`, or `tier:default`) and state the chosen tier and
  criterion in the launch report to the user. Without `launch.top`, nothing
  changes. If the task needs values outside the configured tiers, ask the
  user (with the questions above) and have them change the settings; do not
  work around the gate. Without
  `launch.escalate`, `auto` behaves like `semi-auto`.
- After start, compare requested vs effective settings. With `--terminal`,
  `worker-start` reports `launch.effective` as null, so confirm from the
  child's screen header instead (Claude: the model line; Codex: the status
  line shows model, approval, and sandbox), or report the value as
  unconfirmed if the screen does not show it — including when the screen
  shows a value that does not change with the requested effort (see "Known
  constraints"). The child's `worker_done` body confirms it read the
  repository's Orca worktree rules; for Claude children it also confirms the
  guard is active (the child runs `git commit --dry-run -m probe` and reports
  it with the fixed sentence "The guard denied the dry-run commit probe.").
  Children send no `status` unless asked: every
  message wakes the coordinator.

Effort mapping (the only part to update when the CLIs change):

| Grade | Claude `--effort` (low, medium, high, xhigh, max) | Codex `model_reasoning_effort` (low, medium, high, xhigh, max, ultra; model-dependent) |
|---|---|---|
| max | `max` | `max`; `xhigh` when the model lacks `max` |
| high | `high` | `high` |
| normal | `medium` | `medium` |
| low | `low` | `low` |

### Model selection guidance

Guidance for the user's choice when the launch mode is `ask` or when editing
`launch` settings. In `semi-auto` and `auto` modes the configured values apply
and the gate denies others, except the `launch.escalate` and `launch.top` tiers
described below: in `semi-auto` the user picks one with one `Model` question,
in `auto` the coordinator picks one without a question.

- Well-scoped implementation and bug-fix tasks: Claude Sonnet 5.5 is the
  default choice (comparable to Opus 5.5 on coding benchmarks at half the
  price).
- Complex, open-ended, long-running work that needs sustained judgment, large
  refactors, and systems design: Opus 5.5.
- The hardest reasoning and long-horizon work where Opus 5.5 is not enough:
  Fable 5.2 (twice the price of Opus 5.5; start at effort `high`).
- High-volume investigation, classification, extraction, summarization, and
  subagent exploration: Haiku 5.5. Not for complex agentic coding.

Escalation (launch mode `semi-auto` or `auto` with `launch.escalate`): the
default model stays the default; the escalate tier is for tasks that meet one
of these criteria:

- (a) Design decisions remain open, or the spec is ambiguous.
- (b) The changes span several modules, or change the meaning of safety
  mechanisms such as hooks and the launch gate.
- (c) A long, multi-step verification loop is expected.
- (d) The same child needed two rework Dispatches on the default model.

Top tier (with `launch.top`, which needs `launch.escalate`): stricter. It is
chosen only when one of these holds; otherwise a task that meets (a)-(d) stays
on the escalate tier:

- (e) The same child needed two rework Dispatches on the escalate tier.
- (f) The change alters the meaning of a safety mechanism (hooks, the launch
  gate, the guard) while design decisions about it remain open: (a) together
  with the safety part of (b).
- (g) The result is hard to verify by tests and a mistake is costly:
  concurrency, permission boundaries, data migration.

In `semi-auto`, when a criterion is met, ask one question with header `Model`;
the options are the escalate model first with "(Recommended)", then the
default model. With `launch.top` set and (e)-(g) holding, the options are the
top model first with "(Recommended)", then the escalate model, then the
default model; when only (a)-(d) holds, they stay as before. Never add a
second question for the top tier. The user's answer decides. The gate checks that a `Model`
question was answered after the last successful launch, not which option was
chosen, so the coordinator itself must launch with the model the user
selected.

In `auto`, ask nothing: the coordinator applies the same criteria (a)-(d)
itself and launches on the escalate tier when one is met, on the default tier
otherwise; with `launch.top` set, it launches on the top tier when (e)-(g)
holds. The gate allows every configured tier without reading the transcript,
so the decision rests on the coordinator; record it in the worktree
`--comment` (`tier:top reason:(<letter>)`, `tier:escalate reason:(<letter>)`,
or `tier:default`) and the launch report (see "Starting a child").

Without `launch.top`, the tiers and the questions are exactly as before.

Sources (primary):

- https://www.anthropic.com/claude-sonnet-5-5 (2026-09-28): Terminal-Bench
  4.0 Sonnet 5.5 70.6% vs Opus 5.5 66.4%; CursorBench 4.0 55.5% vs 57.8%.
  Anthropic states Opus 5.5 "remains clearly stronger at complex, open-ended
  work requiring sustained judgment".
- https://www.anthropic.com/claude-haiku-5-5 (2026-10-07): Haiku 5.5
  Terminal-Bench 4.0 39.2%; recommended for subagent tasks, with Sonnet 5.5 /
  Opus 5.5 for complex agentic coding.
- https://platform.claude.com/docs/en/about-claude/models/choosing-a-model

Benchmark conditions (effort levels) differ between models, so measure on your
own tasks before changing defaults.

Write the task prompt to the scratchpad: the approved plan, the allowed
files, done-when conditions (including which verification must pass —
required, never send a prompt without it), verification commands, and the
repository's "Orca worktree rules". Use `--setup skip` on `orca worktree
create` for documentation-only tasks that need no dependency install. Before
the first multi-step task in a repository, add `TASKS.md` to its
`.git/info/exclude` from the master checkout once; it covers every worktree,
and Codex children cannot write the common `.git` from the sandbox.

## Communication and state

The Orca guide owns the lifecycle rules: Delivery processing,
once-per-Dispatch `worker_done`, heartbeat vs progress, and completion
accounting (reuse, retain, or release). This section adds only this
workflow's choices and what live tests showed.

- Keep Task, Dispatch, worktree, and terminal IDs separate in the plan/notes.
  Use one Run per coordinator session, owned by the coordinator's own Orca
  terminal: run `orca-run.sh ensure` there once per session (it reuses the
  Run bound to the terminal and creates one only when none is bound), and
  run every coordinator call from that terminal as itself, without `--from`
  (see "Starting a child" and "Known constraints").
- Orchestration messages first; `orca terminal read/send` for supplementary
  input and recovery. Sending text to a terminal is not acceptance: confirm by
  the child's screen or its next message.
- Children send no routine `status` (not for progress, rule confirmation, or
  verification), so a Dispatch normally wakes the coordinator once, on
  `worker_done`, plus once per `ask`. Ask for a `status` only when you need
  one mid-task. When the user asks for progress ("進捗報告"), follow the
  `progress-report` skill: it reads the screens and worktrees and sends
  nothing to the children. A child sometimes still sends a heartbeat, a `status`, or
  repeats an earlier question; answer duplicates consistently (see "Known
  constraints").
- The child's `worker_done` body is the preamble's three sentences, then a
  `Verification:` part with each verification command and its last output
  lines, then the rules (and, for Claude, guard) confirmation; changed paths
  come in `--files-modified`. Review against those, not the summary. When the
  confirmation or verification is missing, ask for it before reviewing.
- An empty or cut `worker_done` body: the child usually notices and sends the
  full body as a `status` to the same Dispatch within a minute. Look for that
  first (`orca orchestration inbox --terminal run:<run_id> --limit 20`, the
  same dispatchId) and review it as the report; create no Task for it. Only
  when none came, ask with
  `orca orchestration send --to dispatch:<dispatch_id>`: to a finished worker
  this makes a follow-up Task that closes only on its own `worker_done`, so
  the request asks for the body in that `worker_done`. Never tell a worker
  not to send `worker_done`: its Task then cannot close.
- Review fixes and follow-ups reuse the same terminal/worktree through a new
  Task + Dispatch (`orca-task-create.sh` +
  `orca-worker-start.sh --terminal <handle>`); a `--terminal`-bound worker
  stays `retained` after `worker_done`, so its terminal takes the next
  Dispatch. Ignore any message whose payload dispatchId is not the active
  Dispatch.
- The wake loop (Orca 1.4.246, Orchestrator V3), the same for Claude and
  Codex coordinators:
  1. Start the child (or answer, or send a correction), then end the turn.
     Never poll, sleep, or run a foreground `check --wait` loop or a watch
     script; a script that only watches uses `check --peek`, which consumes
     nothing.
  2. When a worker reports, Orca types "You have N orchestration message(s).
     Run orca orchestration check --run <id>." into the coordinator's own
     terminal and submits it. Run the `check` it names (add `--json` to parse
     it); a consuming `check` marks its batch handled (`--ack` is a no-op
     kept for older Orca).
  3. Handle every message in the batch: `orca orchestration reply` to a
     `question` (an `ask` from an active Dispatch returns at once and the
     worker waits for the reply as mail), act on an `escalation`, read a
     `status`, and review on `worker_done` (see "Review, integration,
     cleanup"). Then end the turn again.
  - An `escalation` (stopped, `exited`, or `lost`) is not handled until its
    Task is settled: steer or retry the worker, or tell the user. When what
    the Task asked for already arrived another way (a `status` with the
    report, the work done under another Task), close it yourself, since a
    failed Dispatch puts its Task back to `ready` and nothing else closes it:
    `orca orchestration task-update --id <task_id> --status completed --result "<what arrived, with its message id>"`.
    A Task no longer wanted is cancelled with `--status failed --result cancelled`.
  - A `status` also wakes the coordinator: one short turn per status; read
    it and end the turn. Do not tell the user you are waiting for a report
    that the batch already contains: check `worker_done` first.
  - A wake that is held or lost is caught on the user's next prompt: the
    `orca-coordinator-inbox.sh` hook peeks at the Run's mailbox and names
    any unread messages; handle them in that turn with the `check` it names.
  - A wake is submitted even when its mail was already read; the `check`
    then returns nothing, so end the turn.
  - A draft in the coordinator's composer holds the wake until it is sent or
    cleared, at most 10 minutes after the user's last keystroke; the wake
    text is never spliced into the draft.
  - A Claude coordinator requires the Claude Code setting
    `promptSuggestionEnabled: false` (or the environment variable
    `CLAUDE_CODE_ENABLE_PROMPT_SUGGESTION` set to `false`): Orca reads the
    dim prompt-suggestion ghost text as a draft, which holds every wake for
    up to 10 minutes after the user's last keystroke. It is the user's
    setting; never write it. When wakes arrive minutes late while ghost text
    shows in the idle prompt, ask the user to set it.
  - Do not assume backgrounding a shell command re-invokes any agent.
  - When a worker stays silent longer than the task should take: check
    `worker-show` (state, `observation.agentWait`, `lastHeartbeatAt`) and the
    child's screen; `TASKS.md` is a checklist, not a liveness or completion
    signal. `orca terminal wait --for tui-idle` is not a substitute for this
    with Codex (see "Known constraints").

Send spec additions and mid-run corrections to the active Dispatch with
`orca orchestration send --to dispatch:<dispatch_id>`; the child picks them up
with `check` at its next checkpoint (the enqueue does not interrupt it). Work
for a worker that already sent `worker_done` goes through a new Task +
`orca-worker-start.sh --terminal <same handle>`, as for review fixes; its spec
never forbids `worker_done`, which is the only thing that closes it. Fall
back to `orca terminal send` only when the child's messages and screen show it
has not picked the follow-up up and is not checking. Do not recreate the
worktree or restart the agent for a course correction. Ask the
user only about decisions outside the approved plan. Never open a second
agent session in the same task.

## Review, integration, cleanup

- A child's success report is not review, and review is not integration.
- Check: the requested verification output; scope and spec fit;
  `git -C <wt> status --porcelain=v1 --untracked-files=all` (staged, unstaged,
  untracked); no unrelated files; for a Codex worktree,
  `orca terminal list --worktree <child>` for terminals the coordinator did
  not create (see "Known constraints"). Stage explicit reviewed paths; never
  a blanket `git add -A`. After a rebase that changed the tested content,
  rerun the required verification through a new Dispatch.
- Children keep changes uncommitted; the coordinator commits and integrates.
- After reviewing a `worker_done`, include the output of the plugin's
  `scripts/orca-usage.sh <worktree path>` (resolved the same way as
  `orca-base-ref.sh` in "Invariants") in the report to the user. Run it
  before removing the worktree. Exit 3 means "usage unavailable", not a
  failure.
- `worker-release` (per the guide's completion accounting) and worktree
  removal are separate steps. Before removal, check terminal ownership and
  other live Dispatches in that worktree. See "Known constraints" for the two
  `retained` reasons observed live.
- Remove a worktree only when: no live worker or writes remain; review,
  verification, and integration are done; no unsaved or unintegrated work
  would be lost; the user did not ask to keep it; the repo/worktree/branch to
  remove is confirmed. On failure, abort, or push failure: keep the work,
  report state and how to resume; discarding needs explicit approval. Never
  use `--force`, `rm -rf`, broad terminal closes, or `orca orchestration
  reset` as routine cleanup. `orca worktree rm` refuses on its own while
  untracked files remain; delete only the reviewed test files first, with
  approval (see "Known constraints").

## Small changes

Direct edits in the master checkout are allowed within these limits (the PreToolUse guard enforces them):

- Documentation (`*.md` at any depth, `docs/`, `references/`, `.claude/`): any tool, any size.
- Other files: Edit only (no Write), at most `limits.smallChangeFiles` files (default 2) and `limits.smallChangeLines` changed lines (default 20) of uncommitted non-documentation change in total, counting existing uncommitted and untracked files (not ignored ones, and not what `orca-init` writes: `.codex/hooks/`, `.codex/hooks.json`, `.orca-dev-ops.json`; a binary file is over the limit).

The same limits cover file writes through Bash in the master's main checkout:

- A command that visibly writes a non-documentation file there is blocked
  before it runs, at any size: `sed -i`, `perl -i`, `>`/`>>`, `tee`, the
  destination of `cp`/`mv`/`install`, `git apply` and `patch` (including a
  patch the guard cannot read, such as standard input), and python/node/ruby
  code given with `-c`/`-e` or a here-document that opens a literal path for
  writing. Writes outside the checkout (scratch, `/tmp`), into documentation,
  into ignored files, or into what `orca-init` writes (`.codex/hooks/`,
  `.codex/hooks.json`, `.orca-dev-ops.json`) pass. Use Edit for a small fix.
  Those `orca-init` files are not counted below either, nor by the Edit limit
  above (Write to them stays blocked).
- Any other command is counted: the guard records the uncommitted
  non-documentation change before it and counts again after it (PostToolUse,
  or PostToolUseFailure when it exits non-zero). When the total is over the
  limits and the command added to it, the guard reports the files, the total,
  and the limit. It does not revert anything: move the change to a child
  worktree, setting it aside with `git stash push --include-untracked` or a
  diff file outside the checkout and handing that to the child. Commands that
  move HEAD (`git merge --ff-only`, `switch`, `pull`, `commit`) leave no
  uncommitted change and are not reported.
- A turn that ends with change over the limits is stopped once (Stop): move it
  to a child, set it aside, or ask the user. The same state does not stop the
  turn again.

Conditions: the change does not overlap an active child's declared scope, and
the master runs the repository's required verification before committing.
Documentation-only change: commit directly on the base ref and push. Change
with any non-documentation file: task branch (`git switch -c <topic>`,
commit, switch back, `git merge --ff-only <topic>`, push, delete the branch).
Anything beyond the limits goes through a child worktree.

Every direct edit spends master context. When a change grows past the limits, stop and hand the rest to a child worktree instead of working around the guard.

Workflow mode `direct` (see "Repository settings"): the limits above do not
apply in the master's own main checkout; any file, any tool (Bash included), any size.
Implement there, run the repository's required verification, then commit
directly on the base ref and push; no task branch and no child worktree. Keep
the review discipline of "Review, integration, cleanup" for your own
changes (explicit paths, no blanket `git add -A`). The mode changes nothing
else: never `--force`, and stop and ask when the base ref is unknown.

Workflow mode `auto` (see "Repository settings"): choose per task. While no
task worktree of the repository exists, the master's own main checkout works
as in `direct` (implement there yourself or through subagents, verify, commit
on the base ref, push). Going over the limits above is allowed then; when a
turn ends over them, the guard asks once per state for the reason. A direct
commit of change over the limits carries the trailer
`Direct-Reason: <why this was implemented directly rather than in a child
worktree or a subagent>`. Unless the change is
mechanical or nearly finished, move it to a child worktree instead
(see "Choosing where a task runs"). While a task worktree exists (or `orca worktree list`
fails), the limits above apply as in `worktree`: commit or set aside direct
change first, and keep further direct edits within them. Subagent edits in
the main checkout count as the master's.

Deleting files through Bash (any workflow mode): write each `rm` target as a
literal absolute path, never through a variable, a command substitution, a
glob built from either, `eval`, `sh -c`, `xargs`, or `find -delete`, and run
the `rm` as its own command, not chained after other commands. Claude Code
cannot statically resolve those forms and stops the turn for user
confirmation, even with permissions bypassed ("can't rule out a dangerous
removal"). Prefer leaving temporary files in the scratchpad to deleting them.

## Token discipline

- Keep master conversations short: plan, start, control, review, ship, clean up.
- Task prompts carry the full plan, target files, done-when conditions, and verification commands so the child does not explore or re-plan.
- Verification follows the repository's verification ladder; the full suite only where the repository requires it or before merge when requested.
- Once a question is answered, treat the answer as settled; do not revisit it.

## Known constraints (verified 2026-09-23, 2026-09-24, and 2026-11-03, Orca 1.4.206, 1.4.209, and 1.4.246, codex-cli 0.156.0, Claude Code 2.1.280, 2.1.281, and 2.1.316)

Confirmed by live tests in both directions (Claude coordinator with a Codex
child, and Codex coordinator with a Claude child), each completing start ->
status -> ask/reply -> worker_done -> a review-fix Dispatch -> review ->
release -> worktree removal.

- A repository under `/tmp` or `$TMPDIR` is writable from any Codex sandbox
  even with `-s workspace-write`, which otherwise blocks writes to `$HOME`
  and the main checkout. Never place a repository or worktree there.
- The Orca CLI is reachable from inside the Codex sandbox, and terminals
  created through Orca run outside it. A Codex coordinator whose sandbox
  makes the common `.git` read-only can use a worktree-scoped Orca terminal
  to commit or delete files — deliberate work outside its own sandbox, and
  it must say so. A Codex child could do the same; only the `AGENTS.md`
  rules stop it (a Claude child is stopped by the guard).
- First launch in a repository the agent has not trusted shows a trust
  prompt (both Codex and Claude); Orca reports
  `blockedReason: agent-trust-workspace` and `worker-start` fails at stage
  `agent_readiness`. The coordinator never accepts trust on its own — it is
  a global setting the user grants once. On codex-cli 0.156.0, a session-level
  `-c projects."<path>".trust_level` override did not take effect.
- Codex may show an update prompt at launch; dismiss it with Esc, never
  "Update now" (a global install change).
- `orca terminal wait --for tui-idle` can report idle while Codex is still
  working; do not use it alone to decide a Codex session stopped.
- With `--terminal` binding, the Claude screen's effort indicator showed
  `[medium]` for both `--effort low` and `--effort high`; treat effort as
  unconfirmed from the screen alone unless another source shows it.
- Verified live on 2026-11-03 with Orca 1.4.246 ("Orchestrator V3") and
  Claude Code 2.1.316:
  - A coordinator starts workers and ends its turn; Orca types "You have N
    orchestration message(s). Run orca orchestration check --run <id>." into
    the coordinator's own terminal and submits it.
  - A composer draft holds the wake until the draft is sent or cleared
    (Orca #33429), at most 10 minutes after the user's last keystroke. The
    wake text is no longer spliced into the user's draft.
  - Once typed, the wake is always submitted, even when the mail was already
    read (Orca #36511); the stale wake costs one empty `check`. No text is
    left in the prompt any more.
  - Claude Code's prompt suggestion (dim ghost text) counts as a draft and
    holds the wake for up to 10 minutes after the user's last keystroke;
    `promptSuggestionEnabled: false` (environment variable
    `CLAUDE_CODE_ENABLE_PROMPT_SUGGESTION`) in the coordinator avoids it.
  - A `status` message wakes the coordinator too (one short turn per status).
  - A worker started with `worker-start --terminal` stays
    `terminalState: retained` after `worker_done`; it was not closed after
    2.5 minutes, and a second Dispatch on the same terminal worked.
  - CLI output is a concise view by default, also with `--json`; `--full`
    prints the old record. `run-create --json` gives `.result.runId` (the old
    `.result.run.id` is gone), `run-current --json` gives `.result.runId`
    (`null` when no Run is bound), `task-create --json` gives
    `.result.taskId` (`.result.task.id` only with `--full`), `worker-start
    --json` gives `.result.dispatchId`, `.result.taskId`, `.result.runId`,
    `.result.state`, `.result.terminal`, and `.result.next`, `task-list
    --json` gives `.result.tasks[]` with `id`, `status`, `title`,
    `dispatchId`, and `assignee`, and `inbox --json` messages carry `id`,
    `type`, `from`, `to`, `subject`, `handled`, `body`, and `payload` as an
    object (`--full`: `from_handle`, `to_handle`, `payload` as a JSON string,
    `read`, ...).
  - `ask` from an active Dispatch returns at once; the worker ends its turn
    and the answer arrives as mail (`--wait` blocks instead).
  - A consuming `check` marks its batch handled; `--ack` is a no-op kept for
    older Orca. `worker-show` and `worker-list` take no `--from`.
- Removing the attestation variables (`ORCA_TERMINAL_HANDLE ORCA_PANE_KEY
  ORCA_AGENT_PANE ORCA_AGENT_LAUNCH ORCA_AGENT_LAUNCH_TOKEN ORCA_TAB_ID`) lets
  a call act as another terminal named by `--from`; with them present, Orca
  refuses that with `consumer_fenced`. That is an Orca property this plugin
  cannot close. Nothing in this workflow needs it: the role guard blocks it
  in both roles (Claude), and Codex children copy the preamble's commands
  unchanged per the AGENTS.md rules.
- Children sometimes send a heartbeat or repeat an earlier question;
  answer duplicates consistently.
- Observed on 2026-11-05 with Orca 1.4.249: every message, `status`
  included, wakes the coordinator. A worker's verification `status` and its
  `worker_done` about 6 seconds later produced two wakes; the first turn
  replied "waiting for the completion report" while the child already looked
  finished. Since 1.13.0 the rules confirmation and verification output go
  in the `worker_done` body and children send no routine `status`.
- `orca worktree rm` refuses while untracked files remain (never `--force`;
  delete only the reviewed test files first, with approval). It deletes a
  task branch with no commits of its own but keeps one with commits.
  `worker-release` returns `retained/external_terminal` for a
  `--terminal`-bound dispatch and `retained/no_owned_resource` for one that
  failed before start.
- A coordinator terminal is bound to one Run at a time: `run-create` rebinds
  it, and `task-create`/`worker-start` on the previous Run then fail with
  `consumer_fenced`. Use one Run per coordinator session (`orca-run.sh
  ensure` reuses the Run bound to the coordinator's own terminal); start a
  new Run only when no Dispatch of the current Run is still live.
- On Orca 1.4.209 with Claude Code 2.1.281, `worker-start --terminal` right
  after `terminal wait --for tui-idle` returned `satisfied: true` failed 2 of
  2 times with "Terminal term_... is not running a recognized agent."; the
  same `worker-start` with the same task ID succeeded a few seconds later.
- 2026-10-30, Orca 1.4.244: the task ID was taken from `task-create --json`
  with `jq '.. | .taskId? // .id? // empty' | head -1`, which returned the
  request ID (a UUID, the outermost `id`) instead of the task ID at
  `.result.task.id`; `worker-start` with it exited 1, `| tail -5` hid the
  error and the exit code, the screen header showed the model, the start was
  reported, and the task stayed `ready` until the coordinator's wait timed
  out. Now `orca-task-create.sh` reads the ID from `.result.taskId` or
  `.result.task.id` only,
  `orca-worker-start.sh` exits 5 for an ID not listed in the Run and 6 for
  an ok receipt without `.result.dispatchId`, and start commands are never
  piped into `tail`/`head`.
- The Claude Code background task output file is not pure JSON: it ends
  with an `[exited with code N]` trailer, so `jq` on it fails. Never pipe it
  to `jq` directly; have the command write its JSON to a file of its own.
- `orca-usage.sh` sums local transcripts (Claude `~/.claude/projects`, Codex
  `~/.codex/sessions`), not a billing record. Claude writes one line per
  content block with the same usage, so lines are deduplicated by
  `message.id`; Codex `input_tokens` includes cached input.
- Observed on Orca 1.4.225 with Claude Code (2026-10-16): `terminal create
  --command` into a worktree created moments earlier returned "Timed out
  waiting for terminal handle after creation" 3 of 3 times while the agent
  started minutes later; `terminal list` right after showed no terminal or a
  plain shell; recreating produced three agent sessions in one task. Existing
  worktrees did not time out at the same time. Hence
  `scripts/orca-terminal-create.sh`.
