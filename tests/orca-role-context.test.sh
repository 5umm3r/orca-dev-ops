#!/bin/sh
# Tests for hooks/orca-role-context.sh (SessionStart context per role) with a stub orca.
. "$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)/helpers.sh"
hook="$root/hooks/orca-role-context.sh"

repo="$tmp/dev/my repo"; mkdir -p "$repo"; marker "$repo"; new_repo "$repo"
child="$tmp/work trees/cc-task one"; mkdir -p "$tmp/work trees"
git -C "$repo" worktree add -q -b task-one "$child" || exit 1
# A linked worktree that is not an orca-dev-ops task worktree (cc-*, cx-*), such as a bot's.
bot="$tmp/work trees/vodyanoy"; git -C "$repo" worktree add -q -b bot-task "$bot" || exit 1
plain="$tmp/plain"; mkdir -p "$plain"; new_repo "$plain"
broken="$tmp/broken"; marker "$broken"; printf 'gitdir: %s\n' "$tmp/nowhere" > "$broken/.git"
orca_knows "$repo" main
orca_knows "$child" linked
orca_knows "$bot" linked
orca_knows "$plain" main

# ctx <cwd>: the additionalContext the hook injects (empty when it prints nothing).
ctx() { jq -n --arg cwd "$1" '{cwd:$cwd,hook_event_name:"SessionStart"}' | sh "$hook" | jq -r '.hookSpecificOutput.additionalContext // empty'; }
# has <name> <text> <fixed string>
has() { result "$1" yes "$(printf '%s' "$2" | grep -qF -- "$3" && echo yes || echo no)"; }
lacks() { result "$1" no "$(printf '%s' "$2" | grep -qF -- "$3" && echo yes || echo no)"; }
# few_lines <text>: yes when <text> is at most 6 lines and 900 characters with the plugin root
# counted as "<root>" (the root is wherever the plugin happens to be checked out).
few_lines() {
  printf '%s\n' "$1" | awk -v r="$root" '
    { while ((i = index($0, r)) > 0) $0 = substr($0, 1, i - 1) "<root>" substr($0, i + length(r))
      n++; c += length($0) + 1 }
    END { print (n <= 6 && c - 1 <= 900) ? "yes" : "no" }'
}

# few_lines itself: the budget still bites, and only the root is discounted.
long=$(awk 'BEGIN { while (n++ < 901) printf "x" }')
result "few_lines: 901 characters is too long" no "$(few_lines "$long")"
result "few_lines: 7 lines is too many" no "$(few_lines "$(printf 'a\nb\nc\nd\ne\nf\ng')")"
result "few_lines: the root counts as <root>" yes "$(few_lines "$root$root$root$root$root$root$root$root$root$root$(awk 'BEGIN { while (n++ < 820) printf "x" }')")"
result "few_lines: other text is not discounted" no "$(few_lines "<root><root><root><root><root><root><root><root><root><root>$(awk 'BEGIN { while (n++ < 841) printf "x" }')")"

m=$(ctx "$repo")
has "master: coordinator" "$m" "coordinator"
has "master: orca-dev-ops skill" "$m" "orca-dev-ops"
has "master: base ref helper next to the hooks" "$m" "$root/scripts/orca-base-ref.sh"
lacks "master: no AskUserQuestion" "$m" "AskUserQuestion"
lacks "master: no origin/master" "$m" "origin/master"
result "master: a few lines" yes "$(few_lines "$m")"
m=$(CLAUDE_PLUGIN_ROOT="$tmp/plugin root" ctx "$repo")
has "master: base ref helper under CLAUDE_PLUGIN_ROOT" "$m" "$tmp/plugin root/scripts/orca-base-ref.sh"
has "master, no settings: launch mode ask" "$(ctx "$repo")" "Launch mode: ask"
lacks "master, no settings: no warning" "$(ctx "$repo")" "Settings warning"

# .orca-dev-ops.json in the main checkout
printf '%s\n' '{"launch":{"mode":"auto","agent":"codex","model":"gpt-sol","effort":"xhigh"}}' > "$repo/.orca-dev-ops.json"
m=$(ctx "$repo")
has "master, auto: mode and values" "$m" "Launch mode: auto (agent codex, model gpt-sol, effort xhigh; no Agent/Model/Effort questions)."
result "master, auto: a few lines" yes "$(few_lines "$m")"
lacks "master, auto without escalate: no escalate tier" "$m" "escalate:"
printf '%s\n' '{"launch":{"mode":"auto","agent":"claude","model":"claude-sonnet-5-5","effort":"medium","escalate":{"model":"claude-opus-5-5","effort":"high"}}}' > "$repo/.orca-dev-ops.json"
m=$(ctx "$repo")
has "master, auto with escalate: default tier" "$m" "Launch mode: auto (agent claude, model claude-sonnet-5-5, effort medium;"
has "master, auto with escalate: escalate tier" "$m" "escalate: model claude-opus-5-5, effort high, chosen by the coordinator per the escalation criteria, no question)"
lacks "master, auto with escalate: no Model question" "$m" "only after a Model question"
result "master, auto with escalate: a few lines" yes "$(few_lines "$m")"
lacks "master, auto with escalate only: no top tier" "$m" "top:"
printf '%s\n' '{"launch":{"mode":"auto","agent":"claude","model":"claude-sonnet-5-5","effort":"medium","escalate":{"model":"claude-opus-5-5","effort":"high"},"top":{"model":"claude-fable-5-2","effort":"high"}}}' > "$repo/.orca-dev-ops.json"
m=$(ctx "$repo")
has "master, auto with top: both higher tiers, chosen by the coordinator" "$m" "escalate: model claude-opus-5-5, effort high; top: model claude-fable-5-2, effort high; each chosen by the coordinator per the escalation criteria, no question)"
result "master, auto with top: a few lines" yes "$(few_lines "$m")"
printf '%s\n' '{"launch":{"mode":"semi-auto","agent":"codex","model":"gpt-sol","effort":"xhigh"}}' > "$repo/.orca-dev-ops.json"
m=$(ctx "$repo")
has "master, semi-auto: mode and values" "$m" "Launch mode: semi-auto (agent codex, model gpt-sol, effort xhigh; no Agent/Model/Effort questions)."
lacks "master, semi-auto without escalate: no escalate tier" "$m" "escalate:"
result "master, semi-auto: a few lines" yes "$(few_lines "$m")"
printf '%s\n' '{"launch":{"mode":"semi-auto","agent":"claude","model":"claude-sonnet-5-5","effort":"medium","escalate":{"model":"claude-opus-5-5","effort":"high"}}}' > "$repo/.orca-dev-ops.json"
m=$(ctx "$repo")
has "master, semi-auto with escalate: default tier" "$m" "Launch mode: semi-auto (agent claude, model claude-sonnet-5-5, effort medium;"
has "master, semi-auto with escalate: escalate tier" "$m" "escalate: model claude-opus-5-5, effort high, only after a Model question)"
lacks "master, semi-auto with escalate: not chosen by the coordinator" "$m" "chosen by the coordinator"
lacks "master, semi-auto with escalate only: no top tier" "$m" "top:"
printf '%s\n' '{"launch":{"mode":"semi-auto","agent":"claude","model":"claude-sonnet-5-5","effort":"medium","escalate":{"model":"claude-opus-5-5","effort":"high"},"top":{"model":"claude-fable-5-2","effort":"high"}}}' > "$repo/.orca-dev-ops.json"
m=$(ctx "$repo")
has "master, semi-auto with top: both higher tiers after a Model question" "$m" "escalate: model claude-opus-5-5, effort high; top: model claude-fable-5-2, effort high; each only after a Model question)"
result "master, semi-auto with top: a few lines" yes "$(few_lines "$m")"
result "master, semi-auto with escalate: a few lines" yes "$(few_lines "$m")"
printf '%s\n' '{"launch":{"mode":"ask","escalate":{"model":"claude-opus-5-5","effort":"high"}}}' > "$repo/.orca-dev-ops.json"
m=$(ctx "$repo")
has "master, escalate without auto: launch mode ask" "$m" "Launch mode: ask"
has "master, escalate without auto: warning" "$m" "Settings warning: Ignored $repo/.orca-dev-ops.json"
lacks "master, escalate without auto: no escalate tier" "$m" "escalate: model"
printf '%s\n' '{"launch":{"mode":"auto"}}' > "$repo/.orca-dev-ops.json"
m=$(ctx "$repo")
has "master, invalid: launch mode ask" "$m" "Launch mode: ask"
has "master, invalid: warning" "$m" "Settings warning: Ignored $repo/.orca-dev-ops.json"
rm -f "$repo/.orca-dev-ops.json"

# workflow.mode: "worktree" (the default) keeps the child-worktree lines; "direct" replaces them.
wt_line="- Implementation runs in child task worktrees, not in this checkout."
limits_line="- The PreToolUse guard enforces the direct-edit limits of this checkout."
# worktree_text <label> <context>: the worktree-mode lines, and no direct-mode text.
worktree_text() {
  has "$1: child task worktrees" "$2" "$wt_line"
  has "$1: direct-edit limits" "$2" "$limits_line"
  lacks "$1: no direct-mode text" "$2" "implement in this main checkout"
}
worktree_text "master, no settings" "$(ctx "$repo")"
printf '%s\n' '{"workflow":{"mode":"worktree"}}' > "$repo/.orca-dev-ops.json"
worktree_text "master, worktree mode" "$(ctx "$repo")"
printf '%s\n' '{"workflow":{"mode":"direct"}}' > "$repo/.orca-dev-ops.json"
m=$(ctx "$repo")
has "master, direct: workflow mode named" "$m" "Workflow mode direct"
has "master, direct: implement here without limits" "$m" "implement in this main checkout, with no edit limits"
has "master, direct: commit on the base ref after verification" "$m" "after the repository's verification, commit directly on the base ref and push"
has "master, direct: no child worktrees" "$m" "No child worktrees (\`orca worktree create\` is blocked)"
has "master, direct: switching back is the user's edit" "$m" "switching back is the user's edit of workflow.mode"
lacks "master, direct: no child task worktrees line" "$m" "$wt_line"
lacks "master, direct: no direct-edit limits line" "$m" "$limits_line"
has "master, direct: base ref line kept" "$m" "- The base ref is what \`sh \"$root/scripts/orca-base-ref.sh\"\` prints"
has "master, direct: launch mode line kept" "$m" "Launch mode: ask"
lacks "master, direct: no warning" "$m" "Settings warning"
result "master, direct: a few lines" yes "$(few_lines "$m")"
printf '%s\n' '{"workflow":{"mode":"auto"}}' > "$repo/.orca-dev-ops.json"
m=$(ctx "$repo")
has "master, auto: workflow mode named" "$m" "Workflow mode auto"
has "master, auto: chooses per task" "$m" "choose per task"
has "master, auto: no limits without task worktrees" "$m" "no edit limits while no task worktree exists"
has "master, auto: reason trailer" "$m" "Direct-Reason:"
lacks "master, auto: worktree create not blocked" "$m" "is blocked"
lacks "master, auto: no child task worktrees line" "$m" "$wt_line"
has "master, auto: base ref line kept" "$m" "- The base ref is what \`sh \"$root/scripts/orca-base-ref.sh\"\` prints"
result "master, auto: a few lines" yes "$(few_lines "$m")"
printf '%s\n' '{"workflow":{"mode":"direct"},"launch":{"mode":"auto","agent":"claude","model":"claude-sonnet-5-5","effort":"medium","escalate":{"model":"claude-opus-5-5","effort":"high"},"top":{"model":"claude-fable-5-2","effort":"high"}}}' > "$repo/.orca-dev-ops.json"
m=$(ctx "$repo")
has "master, direct with the longest launch line: direct text" "$m" "implement in this main checkout"
has "master, direct with the longest launch line: launch line" "$m" "each chosen by the coordinator per the escalation criteria, no question)"
result "master, direct with the longest launch line: a few lines" yes "$(few_lines "$m")"
c=$(ctx "$child")
has "child, direct: child text unchanged" "$c" "Implement the plan the coordinator sent and leave all changes uncommitted."
lacks "child, direct: no direct-mode text" "$c" "implement in this main checkout"
printf '%s\n' '{"workflow":{"mode":"foo"}}' > "$repo/.orca-dev-ops.json"
m=$(ctx "$repo")
worktree_text "master, invalid mode" "$m"
has "master, invalid mode: warning" "$m" "Settings warning: Ignored $repo/.orca-dev-ops.json"
rm -f "$repo/.orca-dev-ops.json"

c=$(ctx "$child")
has "child: uncommitted" "$c" "uncommitted"
has "child: orca orchestration" "$c" "orca orchestration"
has "child: worker_done" "$c" "worker_done"
has "child: no routine status" "$c" "Send no routine \`status\`"
has "child: Orca worktree rules" "$c" "Orca worktree rules"
lacks "child: no AskUserQuestion" "$c" "AskUserQuestion"
c=$(ORCA_STUB=fail ctx "$child/sub")
has "child, Orca down, git fallback" "$c" "orca orchestration"

b=$(ctx "$bot")
has "bot worker: not a task worktree" "$b" "not an orca-dev-ops task worktree"
has "bot worker: may commit on its own branch" "$b" "commit on this worktree's own branch"
has "bot worker: explicit push form" "$b" "git push [-u] <remote> HEAD"
has "bot worker: base stays off limits" "$b" "Never push to, merge into, or rebase the base branch"
lacks "bot worker: no leave uncommitted" "$b" "leave all changes uncommitted"
lacks "bot worker: no worker_done procedure" "$b" "worker_done"

u=$(ORCA_STUB=fail ctx "$broken")
has "unknown: role could not be determined" "$u" "could not be determined"
result "unknown: one line" 1 "$(printf '%s\n' "$u" | wc -l | tr -d ' ')"

result "none: out-of-scope repo" "" "$(ctx "$plain")"
result "none: not a repository" "" "$(ctx "$tmp/scratch")"
result "none: no cwd" "" "$(printf '{}' | sh "$hook")"

exit "$fail"
