#!/bin/sh
# Tests for hooks/orca-role-guard.sh in a throwaway HOME with a stub orca and throwaway git repos.
. "$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)/helpers.sh"
guard="$root/hooks/orca-role-guard.sh"

# Main checkout of an in-scope repository; the path has a space and is outside ~/orca/workspaces.
repo="$tmp/dev/my repo"
mkdir -p "$repo/src" "$repo/docs"
for f in src/a.sh src/b.sh src/c.sh README.md; do lines 30 > "$repo/$f"; done
marker "$repo"
new_repo "$repo"
# Its linked worktrees: the child session's own, reached directly and through a symlink, and a sibling.
child="$HOME/work trees/cc-task one"
sibling="$tmp/elsewhere/task two"
mkdir -p "$HOME/work trees" "$tmp/elsewhere"
git -C "$repo" worktree add -q -b task-one "$child" && git -C "$repo" worktree add -q -b task-two "$sibling" || exit 1
ln -s "$HOME/work trees" "$tmp/wt-link"
child_link="$tmp/wt-link/cc-task one"
# Another in-scope repository with a linked worktree.
other="$tmp/other"; mkdir -p "$other"; marker "$other"; new_repo "$other"
git -C "$other" worktree add -q -b t "$tmp/other-task" || exit 1
# A repository that did not opt in; Orca still lists it and its linked worktree.
plain="$tmp/plain"; mkdir -p "$plain"; lines 3 > "$plain/a.sh"; new_repo "$plain"
git -C "$plain" worktree add -q -b t "$tmp/plain-task" || exit 1
# An in-scope worktree whose .git points nowhere: git cannot tell its kind.
broken="$tmp/broken"; marker "$broken"; printf 'gitdir: %s\n' "$tmp/nowhere" > "$broken/.git"
# In-scope checkouts where Orca and git disagree.
git -C "$repo" worktree add -q -b liar "$tmp/liar" || exit 1
liar_main="$tmp/liar-main"; mkdir -p "$liar_main"; marker "$liar_main"; new_repo "$liar_main"

orca_knows "$repo" main
orca_knows "$child" linked
orca_knows "$sibling" linked
orca_knows "$other" main
orca_knows "$tmp/other-task" linked
orca_knows "$plain" main
orca_knows "$tmp/plain-task" linked
orca_knows "$tmp/liar" main
orca_knows "$liar_main" linked

reset() { git -C "$repo" reset -q --hard && git -C "$repo" clean -qfd; }
# Rewrites the first $2 lines of tracked file $1.
change() { awk -v n="$2" 'NR <= n { print "changed " NR; next } { print }' "$repo/$1" > "$tmp/x" && mv "$tmp/x" "$repo/$1"; }

# check <name> <allow|deny> <json>
check() {
  out=$(printf '%s' "$3" | sh "$guard")
  if printf '%s' "$out" | grep -q '"permissionDecision": *"deny"'; then got=deny
  elif [ -z "$out" ]; then got=allow
  else got="unexpected: $out"
  fi
  result "$1" "$2" "$got"
}
# reason <json>: the deny reason the guard gives.
reason() { printf '%s' "$1" | sh "$guard" | jq -r '.hookSpecificOutput.permissionDecisionReason // empty'; }
has() { result "$1" yes "$(printf '%s' "$2" | grep -qF -- "$3" && echo yes || echo no)"; }
lacks() { result "$1" no "$(printf '%s' "$2" | grep -qF -- "$3" && echo yes || echo no)"; }
write() { jq -n --arg cwd "${2:-$repo}" --arg f "$1" '{cwd:$cwd,tool_name:"Write",tool_input:{file_path:$f,content:"x"}}'; }
# edit <path> <new_string line count> [replace_all]
edit() { jq -n --arg cwd "$repo" --arg f "$1" --arg s "$(lines "$2")" --argjson all "${3:-false}" '{cwd:$cwd,tool_name:"Edit",tool_input:{file_path:$f,old_string:"line 1",new_string:$s,replace_all:$all}}'; }
run() { jq -n --arg cwd "${2:-$child}" --arg c "$1" '{cwd:$cwd,tool_name:"Bash",tool_input:{command:$c}}'; }

# --- master: direct-edit limits in the main checkout
check "Write README.md" allow "$(write "$repo/README.md")"
check "Write docs/x.txt" allow "$(write "$repo/docs/x.txt")"
check "Write a/b/SKILL.md" allow "$(write "$repo/a/b/SKILL.md")"
check "Write .claude/settings.json" allow "$(write "$repo/.claude/settings.json")"
check "Write src/new.sh" deny "$(write "$repo/src/new.sh")"
check "Write relative src/rel.sh" deny "$(write src/rel.sh)"
msg=$(reason "$(write "$repo/src/new.sh")")
result "master limit message says base branch" yes "$(printf '%s' "$msg" | grep -q 'base branch' && echo yes)"
result "master limit message never names master as a branch" no "$(printf '%s' "$msg" | grep -Eq 'on master|master checkout' && echo yes || echo no)"

check "Edit 20 lines, clean tree" allow "$(edit "$repo/src/a.sh" 20)"
check "Edit 21 lines, clean tree" deny "$(edit "$repo/src/a.sh" 21)"
check "Edit replace_all non-doc" deny "$(edit "$repo/src/a.sh" 1 true)"

change src/a.sh 15
check "15 existing + Edit same file 6 lines" deny "$(edit "$repo/src/a.sh" 6)"
check "15 existing + Edit same file 5 lines" allow "$(edit "$repo/src/a.sh" 5)"
reset

change src/a.sh 1; change src/b.sh 1
check "a+b changed + Edit c 1 line" deny "$(edit "$repo/src/c.sh" 1)"
check "a+b changed + Edit a 1 line" allow "$(edit "$repo/src/a.sh" 1)"
reset

change README.md 30; lines 70 >> "$repo/README.md"
check "large docs-only change + Edit src 3 lines" allow "$(edit "$repo/src/a.sh" 3)"
reset

lines 10 > "$repo/src/new.sh"; change src/a.sh 1
check "untracked + a changed + Edit b" deny "$(edit "$repo/src/b.sh" 1)"
reset

# --- master: other checkouts
check "master Edit into linked worktree" deny "$(edit "$child/src/a.sh" 1)"
check "master Write into linked worktree README" deny "$(write "$sibling/README.md")"
check "master Edit into linked worktree via symlink" deny "$(edit "$child_link/src/a.sh" 1)"
check "master Write into other repo's linked worktree" deny "$(write "$tmp/other-task/x.md")"
check "master Write src into other in-scope main checkout" deny "$(write "$other/src/x.sh")"
check "master Write docs into other in-scope main checkout" allow "$(write "$other/docs/x.md")"
check "master Write into out-of-scope repo" allow "$(write "$plain/x.sh")"
check "master Write into scratch dir" allow "$(write "$tmp/scratch/x.sh")"
check "master git reset --hard" allow "$(run 'git reset --hard' "$repo")"
check "master rm -rf /tmp/x" allow "$(run 'rm -rf /tmp/x' "$repo")"
check "master git worktree add" deny "$(run 'git worktree add ../x' "$repo")"
check "master orca orchestration worker-start" allow "$(run 'orca orchestration worker-start --task t' "$repo")"

# --- child: Bash
check "child Bash git commit" deny "$(run 'git commit -m x')"
check "child rm -rf node_modules dist" allow "$(run 'rm -rf node_modules dist')"
check "child rm -rf <own>/dist (quoted, space)" allow "$(run "rm -rf \"$child/dist\"")"
check "child rm -rf \$HOME path inside own" allow "$(run 'rm -rf "$HOME/work trees/cc-task one/dist"')"
check "child rm -rf own via symlink" allow "$(run "rm -rf '$child_link/dist'")"
check "child rm -rf dist, cwd via symlink" allow "$(run 'rm -rf dist' "$child_link")"
check "child rm -rf /tmp/x" deny "$(run 'rm -rf /tmp/x')"
check "child rm -r ~/x" deny "$(run 'rm -r ~/x')"
check "child rm --recursive --force \$HOME/orca" deny "$(run 'rm --recursive --force $HOME/orca')"
check "child rm -fr ../other" deny "$(run 'rm -fr ../other')"
check "child rm -rf <own> root" deny "$(run "rm -rf \"$child\"")"
check "child rm -rf main checkout" deny "$(run "rm -rf \"$repo/src\"")"
check "child npm test && rm -rf /" deny "$(run 'npm test && rm -rf /')"
# Backslash-newline is a line continuation outside single quotes, literal inside them.
cont=$(printf '\\\nX'); cont=${cont%X}
check "child rm -rf continued onto /tmp/x" deny "$(run "rm -rf $cont/tmp/x")"
check "child rm -rf \"/tmp/<continued>x\"" deny "$(run "rm -rf \"/tmp/$cont""x\"")"
check "child git -C <main> continued onto checkout" deny "$(run "git -C \"$repo\" ${cont}checkout -b x")"
check "child git continued onto commit" deny "$(run "git ${cont}commit -m x")"
check "child continued rm -rf inside own" allow "$(run "rm -rf $cont\"$child/dist\"")"
check "child continuation inside single quotes stays literal" allow "$(run "printf '%s\\n' 'git ${cont}commit'")"

check "child git status" allow "$(run 'git status')"
check "child git diff" allow "$(run 'git diff')"
check "child git branch -a" allow "$(run 'git branch -a')"
check "child git clean -n" allow "$(run 'git clean -n')"
check "child git push" deny "$(run 'git push origin HEAD')"
check "child git merge" deny "$(run 'git merge main')"
check "child git rebase" deny "$(run 'git rebase origin/main')"
check "child git cherry-pick" deny "$(run 'git cherry-pick abc')"
check "child git am" deny "$(run 'git am x.patch')"
check "child git revert" deny "$(run 'git revert HEAD')"
check "child git reset --hard" deny "$(run 'git reset --hard')"
check "child git reset HEAD~1 --hard" deny "$(run 'git reset HEAD~1 --hard')"
check "child git clean -fd" deny "$(run 'git clean -fd')"
check "child git branch -D x" deny "$(run 'git branch -D x')"
check "child git branch -d x" deny "$(run 'git branch -d x')"
check "child git branch --delete x" deny "$(run 'git branch --delete x')"
check "child git stash drop" deny "$(run 'git stash drop')"
check "child git stash clear" deny "$(run 'git stash clear')"
check "child git update-ref" deny "$(run 'git update-ref -d refs/heads/x')"

check "child git -C <own> status" allow "$(run "git -C \"$child\" status")"
check "child git -C <own> add" allow "$(run "git -C \"$child\" add -A")"
check "child git -C <own via symlink> add" allow "$(run "git -C '$child_link' add -A")"
check "child git -C <other> log" allow "$(run "git -C \"$repo\" log")"
check "child git -C <other> checkout" deny "$(run "git -C \"$repo\" checkout -b x")"
check "child git -C <other, spaces> commit" deny "$(run "git -C \"$repo\" commit -m x")"
check "child git -C ../other add" deny "$(run 'git -C ../other add -A')"
# Wrapper options are skipped like the wrapper itself.
check "child env -i git commit" deny "$(run 'env -i git commit -m x')"
check "child sudo -u someone git push" deny "$(run 'sudo -u someone git push')"
check "child command -p rm -rf /tmp/x" deny "$(run 'command -p rm -rf /tmp/x')"
check "child env -i git -C <other> checkout" deny "$(run "env -i git -C \"$repo\" checkout -b x")"
# A quoted newline stays inside its word: the words after it belong to the same command.
check "child multi-line echo ; git push" deny "$(run "$(printf 'echo "a\nb" ; git push')")"
check "child multi-line echo ; rm -rf /tmp/x" deny "$(run "$(printf 'echo "a\nb" ; rm -rf /tmp/x')")"
check "child multi-line echo argument stays allowed" allow "$(run "$(printf 'echo "a\nrm" -rf /tmp/x')")"
# A report's text is not a command: a here-document body and a quoted argument may name a
# denied command (the worker_done rules confirmation does), while the shell still runs the
# $(...) substitutions of an unquoted body and the commands after its delimiter.
body=$(printf 'cat > done.txt <<EOF\nthe guard denied the dry-run probe (a git commit -m probe)\nI did not run git push or orca worktree create\nEOF\nwc -c done.txt')
check "child heredoc body naming git commit" allow "$(run "$body")"
check "child quoted heredoc body naming git push" allow "$(run "$(printf "cat > r.txt <<'EOF'\ngit push origin HEAD\nEOF")")"
check "child <<- heredoc body with tab-indented delimiter" allow "$(run "$(printf 'cat <<-EOF\n\tgit commit -m x\n\tEOF')")"
check "child quoted --body naming git commit" allow "$(run 'orca orchestration send --type worker_done --body "the guard denied git commit -m probe" --task-id t')"
check "child unquoted heredoc body running \$(git push)" deny "$(run "$(printf 'cat <<EOF\nresult: $(git push origin HEAD)\nEOF')")"
check "child unquoted heredoc body running \`git commit\`" deny "$(run "$(printf 'cat <<EOF\nresult: `git commit -m x`\nEOF')")"
check "child git push after a heredoc delimiter" deny "$(run "$(printf 'cat > r.txt <<EOF\nreport\nEOF\ngit push')")"
check "child git commit on the heredoc line" deny "$(run "$(printf 'cat <<EOF > r.txt && git commit -m x\nreport\nEOF')")"
check "child here-string is not a heredoc" deny "$(run "$(printf 'cat <<< x\ngit push')")"
check "child shift in arithmetic is not a heredoc" deny "$(run "$(printf 'echo $((1<<2))\ngit push')")"
check "child bash -c git commit" deny "$(run 'bash -c "git commit -m x"')"
check "child xargs git push" deny "$(run 'echo x | xargs git push')"
check "child /usr/bin/git commit" deny "$(run '/usr/bin/git commit -m x')"

check "child npm test" allow "$(run 'npm test')"
check "child npm publish" deny "$(run 'npm publish')"
check "child pnpm publish" deny "$(run 'pnpm publish --no-git-checks')"
check "child yarn publish" deny "$(run 'yarn publish')"
check "child gh pr merge" deny "$(run 'gh pr merge 1 --squash')"
check "child gh pr view" allow "$(run 'gh pr view 1')"
check "child gh repo delete" deny "$(run 'gh repo delete x --yes')"
check "child gh release create" deny "$(run 'gh release create v1')"
check "child gh release upload" deny "$(run 'gh release upload v1 a.zip')"
check "child supabase db reset" deny "$(run 'supabase db reset')"
check "child npx supabase db push" deny "$(run 'npx supabase db push')"
check "child wrangler deploy" deny "$(run 'npx wrangler deploy')"
check "child wrangler delete" deny "$(run 'wrangler delete')"
check "child firebase deploy" deny "$(run 'firebase deploy --only hosting')"

# --- child: orca CLI
for s in ask send check reply dispatch-show worker-show run-current task-list inbox request-show; do
  check "child orca orchestration $s" allow "$(run "orca orchestration $s --json")"
done
check "child orca orchestration --help" allow "$(run 'orca orchestration --help')"
for s in worker-start dispatch run-create run-use reset worker-stop worker-abandon worker-release worker-retain task-create task-update gate-create gate-resolve gate-list run-list worker-read; do
  check "child orca orchestration $s" deny "$(run "orca orchestration $s --json")"
done
check "child chained orca orchestration worker-start" deny "$(run 'orca orchestration check --json && orca orchestration worker-start --worktree new-child')"
check "child /usr/local/bin/orca orchestration reset" deny "$(run '/usr/local/bin/orca orchestration reset --all')"
# Master-only verbs behind env -u stay blocked like the plain forms.
for s in worker-start run-create task-create; do
  check "child env -u orca orchestration $s" deny "$(run "env -u ORCA_TERMINAL_HANDLE orca orchestration $s --json")"
done
# The attestation variables removed or reassigned on an orca orchestration call: denied for
# every role, since every call runs as the calling terminal.
for c in \
  'env -u ORCA_TERMINAL_HANDLE -u ORCA_PANE_KEY -u ORCA_AGENT_PANE -u ORCA_AGENT_LAUNCH -u ORCA_AGENT_LAUNCH_TOKEN -u ORCA_TAB_ID orca orchestration send --from term_m --to term_x' \
  'env -u ORCA_TAB_ID orca orchestration check --terminal term_m --json' \
  'env -uORCA_PANE_KEY orca orchestration reply --from term_m' \
  'env --unset ORCA_AGENT_LAUNCH_TOKEN orca orchestration ask --from term_m' \
  'env --unset=ORCA_AGENT_PANE orca orchestration send --from term_m' \
  'env -i PATH=/usr/bin orca orchestration send --from term_m' \
  'env -u X -i orca orchestration send' \
  'env - orca orchestration check --terminal term_m' \
  'env --ignore-environment orca orchestration check' \
  'unset ORCA_TERMINAL_HANDLE; orca orchestration send --from term_m' \
  'unset -v FOO ORCA_AGENT_LAUNCH && orca orchestration send' \
  'ORCA_TERMINAL_HANDLE=term_m orca orchestration send --from term_m' \
  'export ORCA_TAB_ID=x; orca orchestration check --terminal term_m' \
  'env ORCA_PANE_KEY= orca orchestration ask --from term_m' \
  "sh -c 'env -u ORCA_TAB_ID orca orchestration check --terminal term_m'" \
  "$(printf 'env -u ORCA_TERMINAL_HANDLE \\\n  orca orchestration send --from term_m')"; do
  check "child impersonation: $c" deny "$(run "$c")"
  check "master impersonation: $c" deny "$(run "$c" "$repo")"
done
has "child impersonation: reason" "$(reason "$(run 'env -u ORCA_TAB_ID orca orchestration send')")" "runs as the calling terminal"
has "master impersonation: reason" "$(reason "$(run 'env -u ORCA_TAB_ID orca orchestration send' "$repo")")" "Orca environment unchanged"
lacks "impersonation: no mailbox in the reason" "$(reason "$(run 'env -u ORCA_TAB_ID orca orchestration send' "$repo")")" "mailbox"
# Not impersonation: other variables, or no orchestration call.
check "child env -u other variable orca orchestration send" allow "$(run 'env -u FOO orca orchestration send --json')"
check "child ORCA_OTHER= orca orchestration send" allow "$(run 'ORCA_TERMINAL_HANDLE_X=1 orca orchestration send --json')"
check "child env -i without orchestration" allow "$(run 'env -i PATH=/usr/bin sh tests/x.test.sh')"
check "child echo of the variable" allow "$(run 'echo "$ORCA_TERMINAL_HANDLE"; orca orchestration check --json')"
check "child env -u without orchestration" allow "$(run 'env -u ORCA_TAB_ID sh tests/x.test.sh')"
check "master env -u without orchestration" allow "$(run 'env -u ORCA_TAB_ID sh tests/x.test.sh' "$repo")"
check "master orca orchestration send" allow "$(run 'orca orchestration send --to term_x --json' "$repo")"
# task-create is master-only, also through the wrapper script.
for c in \
  'sh scripts/orca-task-create.sh --run r --title t --spec s' \
  'sh "$ROOT/scripts/orca-task-create.sh" --run r --title t --spec s' \
  '"${CLAUDE_PLUGIN_ROOT}/scripts/orca-task-create.sh" --run r --title t --spec s' \
  "sh 'scripts/orca-task-create.sh' '--run' r --title t --spec s" \
  'id=$(sh scripts/orca-task-create.sh --run r --title t --spec s)' \
  "bash -c 'sh scripts/orca-task-create.sh --run r --title t --spec s'" \
  'cd x && sh scripts/orca-task-create.sh --run r --title t --spec s | head -1'; do
  check "child task-create wrapper: $c" deny "$(run "$c")"
done
has "child task-create: reason" "$(reason "$(run 'sh scripts/orca-task-create.sh --run r --title t --spec s')")" "master-only"
lacks "child task-create: no mailbox in the reason" "$(reason "$(run 'sh scripts/orca-task-create.sh --run r --title t --spec s')")" "mailbox"
check "child sh -n of the task-create script" allow "$(run 'sh -n scripts/orca-task-create.sh')"
check "child cat of the task-create script" allow "$(run 'cat scripts/orca-task-create.sh')"
check "child grep in the task-create script" allow "$(run 'grep -n exit scripts/orca-task-create.sh')"
check "child task-create test" allow "$(run 'sh tests/orca-task-create.test.sh')"
check "master orca-task-create.sh" allow "$(run 'sh scripts/orca-task-create.sh --run r --title t --spec s' "$repo")"
# The run and worker-start wrappers: no orchestration verb in the command line itself.
check "master orca-run.sh ensure" allow "$(run 'sh scripts/orca-run.sh ensure' "$repo")"
check "master orca-worker-start.sh" allow "$(run 'sh scripts/orca-worker-start.sh --run r --task task_1 --terminal t --worktree w' "$repo")"
for s in create rm remove set; do
  check "child orca worktree $s" deny "$(run "orca worktree $s --worktree name:x")"
done
for s in current list show ps; do
  check "child orca worktree $s" allow "$(run "orca worktree $s --json")"
done
for s in create close send split; do
  check "child orca terminal $s" deny "$(run "orca terminal $s --terminal t")"
done
for s in read list show wait; do
  check "child orca terminal $s" allow "$(run "orca terminal $s --terminal t")"
done

# --- child: edits
check "child Write own" allow "$(write "$child/src/new.sh" "$child")"
check "child Write own, relative" allow "$(write src/rel.sh "$child")"
check "child Write own via symlink" allow "$(write "$child_link/src/new.sh" "$child")"
check "child Write own, cwd via symlink" allow "$(write "$child_link/src/new.sh" "$child_link")"
check "child Write main checkout" deny "$(write "$repo/src/a.sh" "$child")"
check "child Write main checkout README" deny "$(write "$repo/README.md" "$child")"
check "child Write main checkout, relative .." deny "$(write "../../../dev/my repo/x.sh" "$child")"
check "child Write sibling worktree" deny "$(write "$sibling/x.sh" "$child")"
check "child Write other in-scope repo" deny "$(write "$other/x.sh" "$child")"
check "child Write other repo's linked worktree" deny "$(write "$tmp/other-task/x.sh" "$child")"
check "child Write out-of-scope repo" allow "$(write "$plain/x.sh" "$child")"
check "child Write /tmp" allow "$(write /tmp/orca-guard-test.txt "$child")"
check "child Write scratch dir" allow "$(write "$tmp/scratch/new/x.txt" "$child")"

# --- applicability and role detection
check "out-of-scope main: Write" allow "$(write "$plain/src/x.sh" "$plain")"
check "out-of-scope main: git worktree add" allow "$(run 'git worktree add ../y' "$plain")"
check "out-of-scope linked: git commit" allow "$(run 'git commit -m x' "$tmp/plain-task")"
check "out-of-scope linked: orca worktree create" allow "$(run 'orca worktree create x' "$tmp/plain-task")"
check "non-repo cwd: Write" allow "$(write "$repo/src/x.sh" "$tmp/scratch")"

export ORCA_STUB=fail
check "Orca down, git fallback: child git commit" deny "$(run 'git commit -m x')"
check "Orca down, git fallback: child Write own" allow "$(write "$child/x.sh" "$child")"
check "Orca down, git fallback: child Write main" deny "$(write "$repo/x.sh" "$child")"
check "Orca down, git fallback: master Write src" deny "$(write "$repo/src/new.sh")"
check "Orca down, git fallback: master Write README" allow "$(write "$repo/README.md")"
check "Orca down, out-of-scope linked: git commit" allow "$(run 'git commit -m x' "$tmp/plain-task")"
check "Orca down, git broken: Write own" deny "$(write "$broken/x.sh" "$broken")"
check "Orca down, git broken: Write scratch" deny "$(write "$tmp/scratch/x.sh" "$broken")"
check "Orca down, git broken: ls" allow "$(run 'ls -la' "$broken")"
check "Orca down, git broken: git status" allow "$(run 'git status' "$broken")"
check "Orca down, git broken: git commit" deny "$(run 'git commit -m x' "$broken")"
check "Orca down, git broken: git push" deny "$(run 'git push' "$broken")"
check "Orca down, git broken: rm -rf /tmp/x" deny "$(run 'rm -rf /tmp/x' "$broken")"
check "Orca down, git broken: orca orchestration worker-start" deny "$(run 'orca orchestration worker-start' "$broken")"
msg=$(reason "$(write "$broken/x.sh" "$broken")")
result "unknown message explains the role" yes "$(printf '%s' "$msg" | grep -q 'could not be determined' && echo yes)"
export ORCA_STUB=garbage
check "Orca garbage, git fallback: child git commit" deny "$(run 'git commit -m x')"
check "Orca garbage, git fallback: master Write README" allow "$(write "$repo/README.md")"
unset ORCA_STUB
check "Orca not-found, git broken: Write own" deny "$(write "$broken/x.sh" "$broken")"
check "Orca main vs git linked: Write own" deny "$(write "$tmp/liar/x.md" "$tmp/liar")"
check "Orca main vs git linked: git commit" deny "$(run 'git commit -m x' "$tmp/liar")"
check "Orca linked vs git main: Write README" deny "$(write "$liar_main/README.md" "$liar_main")"

# --- .orca-dev-ops.json limits (read from the main checkout)
# The main repo already has 3 task worktrees (child, sibling, liar): the default limit is reached.
check "maxWorktrees default 3 reached: orca worktree create" deny "$(run 'orca worktree create --name cc-x --json' "$repo")"
has "maxWorktrees reached: message" "$(reason "$(run 'orca worktree create --name cc-x' "$repo")")" "already has 3 task worktree(s) and the limit is 3"
check "maxWorktrees reached: orca worktree list passes" allow "$(run 'orca worktree list --json' "$repo")"
check "maxWorktrees reached: create only mentioned passes" allow "$(run 'echo "orca worktree create"' "$repo")"

lim="$tmp/lim repo"; mkdir -p "$lim/src"; lines 30 > "$lim/src/a.sh"; lines 30 > "$lim/src/b.sh"; marker "$lim"
printf '%s\n' '{"limits":{"maxWorktrees":1,"smallChangeFiles":1,"smallChangeLines":5}}' > "$lim/.orca-dev-ops.json"
new_repo "$lim"; orca_knows "$lim" main
# setcfg <json>: commits <json> as the lim repo's settings, so it is not an uncommitted change.
setcfg() { printf '%s\n' "$1" > "$lim/.orca-dev-ops.json" && git -C "$lim" add .orca-dev-ops.json && git -C "$lim" commit -q -m cfg; }
edit_in() { jq -n --arg cwd "$1" --arg f "$2" --arg s "$(lines "$3")" '{cwd:$cwd,tool_name:"Edit",tool_input:{file_path:$f,old_string:"line 1",new_string:$s}}'; }
check "custom limit: Edit 5 lines allows" allow "$(edit_in "$lim" "$lim/src/a.sh" 5)"
check "custom limit: Edit 6 lines denies" deny "$(edit_in "$lim" "$lim/src/a.sh" 6)"
has "custom limit: message names the limits" "$(reason "$(edit_in "$lim" "$lim/src/a.sh" 6)")" "at most 1 file and 5 changed lines"
awk 'NR == 1 { print "changed"; next } { print }' "$lim/src/a.sh" > "$tmp/x" && mv "$tmp/x" "$lim/src/a.sh"
check "custom limit: second file denies" deny "$(edit_in "$lim" "$lim/src/b.sh" 1)"
check "custom limit: same file allows" allow "$(edit_in "$lim" "$lim/src/a.sh" 1)"
git -C "$lim" checkout -q -- src/a.sh
check "maxWorktrees 1, none yet: create allows" allow "$(run 'orca worktree create --name cc-x' "$lim")"
git -C "$lim" worktree add -q -b t1 "$tmp/lim-task" || exit 1
check "maxWorktrees 1 reached: create denies" deny "$(run 'cd x && orca worktree create --name cc-y' "$lim")"
printf '%s\n' '{"limits":{"maxWorktrees":2}}' > "$tmp/lim-task/.orca-dev-ops.json"
check "maxWorktrees: the worktree's copy is ignored" deny "$(run 'orca worktree create --name cc-y' "$lim")"
setcfg '{"limits":{"maxWorktrees":2}}'
check "maxWorktrees 2, one task worktree: create allows" allow "$(run 'orca worktree create --name cc-y' "$lim")"
export ORCA_STUB=fail
check "count failure (Orca down): create denies" deny "$(run 'orca worktree create --name cc-y' "$lim")"
has "count failure: message" "$(reason "$(run 'orca worktree create --name cc-y' "$lim")")" "Could not count this repository's task worktrees"
unset ORCA_STUB
export ORCA_STUB_WORKTREE_LIST=truncated
check "count failure (truncated list): create denies" deny "$(run 'orca worktree create --name cc-y' "$lim")"
unset ORCA_STUB_WORKTREE_LIST
setcfg '{"limits":{"maxWorktrees":0}}'
check "invalid config: default limit 3 applies" allow "$(run 'orca worktree create --name cc-y' "$lim")"
check "invalid config: default small-change limit applies" allow "$(edit_in "$lim" "$lim/src/a.sh" 20)"
has "invalid config: deny carries the warning" "$(reason "$(edit_in "$lim" "$lim/src/a.sh" 21)")" "Settings warning: Ignored $lim/.orca-dev-ops.json"
git -C "$lim" rm -q .orca-dev-ops.json && git -C "$lim" commit -q -m cfg
check "no config: default small-change limit applies" allow "$(edit_in "$lim" "$lim/src/a.sh" 20)"

# A child never edits .orca-dev-ops.json, not even its own copy.
check "child Write own .orca-dev-ops.json" deny "$(write "$child/.orca-dev-ops.json" "$child")"
check "child Write own .orca-dev-ops.json, relative" deny "$(write .orca-dev-ops.json "$child")"
check "child Edit own .orca-dev-ops.json" deny "$(jq -n --arg cwd "$child" --arg f "$child/.orca-dev-ops.json" '{cwd:$cwd,tool_name:"Edit",tool_input:{file_path:$f,old_string:"a",new_string:"b"}}')"
check "child Write .orca-dev-ops.json in a subdirectory" allow "$(write "$child/sub/.orca-dev-ops.json" "$child")"
check "master Edit .orca-dev-ops.json within the limits" allow "$(edit_in "$lim" "$lim/.orca-dev-ops.json" 3)"

# --- workflow.mode "direct" (read from the main checkout): the master implements in its own main
# checkout without the small-change limits and creates no task worktrees; child rules stay.
dm="$tmp/direct repo"; mkdir -p "$dm/src"
for f in a b c; do lines 30 > "$dm/src/$f.sh"; done
marker "$dm"
printf '%s\n' '{"workflow":{"mode":"direct"}}' > "$dm/.orca-dev-ops.json"
new_repo "$dm"; orca_knows "$dm" main
# One task worktree, below the default limit of 3, so a worktree-mode create is allowed.
dm_child="$tmp/direct task"
git -C "$dm" worktree add -q -b direct-task "$dm_child" || exit 1
orca_knows "$dm_child" linked
# dcfg <json | none>: commits <json> as the direct repo's settings, or removes the file.
dcfg() {
  if [ "$1" = none ]; then git -C "$dm" rm -q .orca-dev-ops.json
  else printf '%s\n' "$1" > "$dm/.orca-dev-ops.json" && git -C "$dm" add .orca-dev-ops.json
  fi && git -C "$dm" commit -q -m cfg || exit 1
}
dchange() { awk 'NR == 1 { print "changed"; next } { print }' "$dm/$1" > "$tmp/x" && mv "$tmp/x" "$dm/$1"; }
# dm_ops <label> <allow|deny>: the master's non-documentation edits in its own main checkout,
# each beyond what the small-change limits allow.
dm_ops() {
  check "$1: master Write src/new.sh" "$2" "$(write "$dm/src/new.sh" "$dm")"
  check "$1: master Write relative src/rel.sh" "$2" "$(write src/rel.sh "$dm")"
  check "$1: master Edit 25 lines" "$2" "$(edit_in "$dm" "$dm/src/a.sh" 25)"
  check "$1: master Edit replace_all" "$2" "$(jq -n --arg cwd "$dm" --arg f "$dm/src/a.sh" '{cwd:$cwd,tool_name:"Edit",tool_input:{file_path:$f,old_string:"line 1",new_string:"x",replace_all:true}}')"
  check "$1: master NotebookEdit" "$2" "$(jq -n --arg cwd "$dm" --arg f "$dm/src/n.ipynb" '{cwd:$cwd,tool_name:"NotebookEdit",tool_input:{notebook_path:$f,new_source:"x"}}')"
  dchange src/a.sh; dchange src/b.sh
  check "$1: master Edit a third changed file" "$2" "$(edit_in "$dm" "$dm/src/c.sh" 1)"
  git -C "$dm" checkout -q -- src
}
dm_ops "direct" allow
check "direct: master Write README.md" allow "$(write "$dm/README.md" "$dm")"
check "direct: master Edit .orca-dev-ops.json" allow "$(edit_in "$dm" "$dm/.orca-dev-ops.json" 25)"
check "direct: master orca worktree create" deny "$(run 'orca worktree create --name cc-x --json' "$dm")"
msg=$(reason "$(run 'orca worktree create --name cc-x' "$dm")")
has "direct: create message names workflow.mode" "$msg" "sets workflow.mode \"direct\""
has "direct: create message says where to implement" "$msg" "implement in this main checkout and commit directly on the base ref"
has "direct: create message leaves the switch to the user" "$msg" "the user sets workflow.mode to \"worktree\"; do not edit it on your own"
lacks "direct: create message is not the worktree count" "$msg" "task worktree(s)"
export ORCA_STUB=fail
has "direct, Orca down: create denied before counting" "$(reason "$(run 'orca worktree create --name cc-x' "$dm")")" "sets workflow.mode \"direct\""
unset ORCA_STUB
check "direct: master orca worktree list" allow "$(run 'orca worktree list --json' "$dm")"
check "direct: master git worktree add" deny "$(run 'git worktree add ../x' "$dm")"
check "direct: master git commit" allow "$(run 'git commit -m x' "$dm")"
check "direct: master Edit into its linked worktree" deny "$(edit_in "$dm" "$dm_child/src/a.sh" 1)"
check "direct: master Write into its linked worktree" deny "$(write "$dm_child/src/x.sh" "$dm")"
check "direct: master Write into its linked worktree README" deny "$(write "$dm_child/README.md" "$dm")"
# Only the master's own main checkout: another repository's coordinator keeps the limits there.
check "direct: master of another repo Write src" deny "$(write "$dm/src/x.sh" "$repo")"
check "direct: master of another repo Edit 25 lines" deny "$(edit_in "$repo" "$dm/src/a.sh" 25)"
# Child sessions in a direct-mode repository: the child rules, unchanged.
check "direct: child git commit" deny "$(run 'git commit -m x' "$dm_child")"
check "direct: child orca worktree create" deny "$(run 'orca worktree create --name x' "$dm_child")"
check "direct: child Write own" allow "$(write "$dm_child/src/new.sh" "$dm_child")"
check "direct: child Write main checkout" deny "$(write "$dm/src/a.sh" "$dm_child")"
check "direct: child Write main checkout README" deny "$(write "$dm/README.md" "$dm_child")"
check "direct: child Write own .orca-dev-ops.json" deny "$(write "$dm_child/.orca-dev-ops.json" "$dm_child")"
# The same operations in worktree mode, without a file, and with an invalid mode: as before.
dcfg '{"workflow":{"mode":"worktree"}}'
dm_ops "worktree mode" deny
check "worktree mode: create below the limit" allow "$(run 'orca worktree create --name cc-x' "$dm")"
msg=$(reason "$(write "$dm/src/new.sh" "$dm")")
has "worktree mode: the limit message" "$msg" "Implementation happens in a child worktree"
lacks "worktree mode: no direct-mode text" "$msg" "workflow.mode"
dcfg none
dm_ops "no settings" deny
check "no settings: create below the limit" allow "$(run 'orca worktree create --name cc-x' "$dm")"
dcfg '{"workflow":{"mode":"foo"}}'
dm_ops "invalid mode" deny
check "invalid mode: create below the limit" allow "$(run 'orca worktree create --name cc-x' "$dm")"
msg=$(reason "$(write "$dm/src/new.sh" "$dm")")
has "invalid mode: deny carries the warning" "$msg" "Settings warning: Ignored $dm/.orca-dev-ops.json"
has "invalid mode: warning names the key" "$msg" 'workflow.mode must be "worktree", "direct", or "auto"'
check "invalid mode: default small-change limit applies" allow "$(edit_in "$dm" "$dm/src/a.sh" 20)"
dcfg '{"workflow":{"mode":"direct"},"limits":{"maxWorktrees":1,"smallChangeFiles":0,"smallChangeLines":0}}'
check "direct with limits 0: master Edit 25 lines" allow "$(edit_in "$dm" "$dm/src/a.sh" 25)"
has "direct with limits 0: create denied for the mode, not the count" "$(reason "$(run 'orca worktree create --name cc-x' "$dm")")" "sets workflow.mode \"direct\""

# --- workflow.mode "auto": no edit limits in the master's own main checkout while no task
# worktree exists; while one exists (or Orca cannot list them) the worktree-mode limits apply.
am="$tmp/auto repo"; mkdir -p "$am/src"
for f in a b c; do lines 30 > "$am/src/$f.sh"; done
marker "$am"
printf '%s\n' '{"workflow":{"mode":"auto"}}' > "$am/.orca-dev-ops.json"
new_repo "$am"; orca_knows "$am" main
am_nb() { jq -n --arg cwd "$am" --arg f "$am/src/n.ipynb" '{cwd:$cwd,tool_name:"NotebookEdit",tool_input:{notebook_path:$f,new_source:"x"}}'; }
check "auto, no child: master Edit 25 lines" allow "$(edit_in "$am" "$am/src/a.sh" 25)"
check "auto, no child: master Write src/new.sh" allow "$(write "$am/src/new.sh" "$am")"
check "auto, no child: master NotebookEdit" allow "$(am_nb)"
check "auto, no child: bash write" allow "$(jq -n --arg cwd "$am" '{hook_event_name:"PreToolUse",cwd:$cwd,tool_name:"Bash",tool_use_id:"toolu_am",tool_input:{command:"echo x > src/x.sh"}}')"
check "auto, no child: orca worktree create" allow "$(run 'orca worktree create --name cc-x --json' "$am")"
check "auto: master of another repo Edit 25 lines" deny "$(edit_in "$repo" "$am/src/a.sh" 25)"
export ORCA_STUB_WORKTREE_LIST=truncated
check "auto, list truncated: master Edit 25 lines" deny "$(edit_in "$am" "$am/src/a.sh" 25)"
check "auto, list truncated: master Write src/new.sh" deny "$(write "$am/src/new.sh" "$am")"
check "auto, list truncated: master Edit 1 line" allow "$(edit_in "$am" "$am/src/a.sh" 1)"
unset ORCA_STUB_WORKTREE_LIST
# Orca is asked for the task worktrees only for an edit the limits would deny.
am_lists() { export ORCA_STUB_LOG="$tmp/am-calls"; : > "$ORCA_STUB_LOG"; printf '%s' "$1" | sh "$guard" >/dev/null; unset ORCA_STUB_LOG; grep -c '^worktree list' "$tmp/am-calls"; }
n1=$(am_lists "$(edit_in "$am" "$am/src/a.sh" 1)")
n25=$(am_lists "$(edit_in "$am" "$am/src/a.sh" 25)")
result "auto: an Edit within the limits does not list task worktrees" 0 "$n1"
result "auto: an Edit over the limits lists them once" 1 "$n25"
# Change over the limits made while no task worktree existed, then a child appears.
lines 60 > "$am/src/a.sh"
am_child="$tmp/auto task"
git -C "$am" worktree add -q -b auto-task "$am_child" && orca_knows "$am_child" linked || exit 1
check "auto, over the limit then child: master Edit 1 line" deny "$(edit_in "$am" "$am/src/b.sh" 1)"
git -C "$am" checkout -q -- src
check "auto, child: master Edit 25 lines" deny "$(edit_in "$am" "$am/src/a.sh" 25)"
check "auto, child: master Write src/new.sh" deny "$(write "$am/src/new.sh" "$am")"
check "auto, child: master NotebookEdit" deny "$(am_nb)"
check "auto, child: bash write" deny "$(jq -n --arg cwd "$am" '{hook_event_name:"PreToolUse",cwd:$cwd,tool_name:"Bash",tool_use_id:"toolu_am",tool_input:{command:"echo x > src/x.sh"}}')"
check "auto, child: master Edit 1 line" allow "$(edit_in "$am" "$am/src/a.sh" 1)"
has "auto, child: deny message is the worktree-mode limit" "$(reason "$(edit_in "$am" "$am/src/a.sh" 25)")" "limits.smallChangeFiles, limits.smallChangeLines"

# --- slow Orca CLI: the call is cut off at ORCA_CLI_TIMEOUT and the role falls back to git
reset
unset ORCA_STUB
# A PATH without timeout and gtimeout, so orca_cli takes the perl branch (stock macOS).
nobin="$tmp/nobin"; mkdir -p "$nobin"
for d in $(printf '%s' "$PATH" | tr ':' ' '); do
  for f in "$d"/*; do
    [ -x "$f" ] && [ ! -d "$f" ] || continue
    case "${f##*/}" in timeout | gtimeout) continue ;; esac
    [ -e "$nobin/${f##*/}" ] || ln -s "$f" "$nobin/${f##*/}"
  done
done
# timed <name> <allow|deny> <json> <max seconds>: check, and the guard also finishes in time.
timed() {
  t0=$(date +%s)
  check "$1" "$2" "$3"
  result "$1: finishes within $4 s" yes "$([ $(($(date +%s) - t0)) -lt "$4" ] && echo yes)"
}
export ORCA_CLI_TIMEOUT=1 ORCA_STUB_DELAY=5
if command -v perl >/dev/null 2>&1; then
  saved_path=$PATH
  PATH=$nobin
  result "slow Orca: no timeout or gtimeout on PATH" no "$(command -v timeout >/dev/null 2>&1 || command -v gtimeout >/dev/null 2>&1 && echo yes || echo no)"
  timed "slow Orca (perl bound), git fallback: master Write README" allow "$(write "$repo/README.md")" 4
  timed "slow Orca (perl bound), git fallback: master edit within limits" allow "$(edit "$repo/src/a.sh" 5)" 4
  timed "slow Orca (perl bound), git fallback: child git commit" deny "$(run 'git commit -m x')" 4
  PATH=$saved_path
else
  echo "SKIP slow Orca (perl bound): perl is missing"
fi
timed "slow Orca (default PATH), git fallback: master Write README" allow "$(write "$repo/README.md")" 4
timed "slow Orca (default PATH), git fallback: child git commit" deny "$(run 'git commit -m x')" 4
# The stub answers within the bound: Orca's answer counts as before.
export ORCA_CLI_TIMEOUT=3 ORCA_STUB_DELAY=1
timed "Orca within the bound: master Write README" allow "$(write "$repo/README.md")" 4
timed "Orca within the bound: child git commit" deny "$(run 'git commit -m x')" 4
timed "Orca within the bound: master Write src" deny "$(write "$repo/src/new.sh")" 4
unset ORCA_CLI_TIMEOUT ORCA_STUB_DELAY

# --- linked worktrees that are not orca-dev-ops task worktrees (cc-*, cx-*), such as the ones an
# Orca bot dispatches workers into: commit on the own branch and push it explicitly are allowed;
# base-branch commits and pushes, other refspecs, force, merge, and rebase stay denied.
git init -q --bare "$tmp/remote.git" && git -C "$repo" remote add origin "$tmp/remote.git" \
  && git -C "$repo" push -q origin main && git -C "$repo" push -q origin main:release \
  && git -C "$repo" remote set-head origin main || exit 1
ws="$tmp/workspaces/my repo"; mkdir -p "$ws"
bot="$ws/vodyanoy"; codex_task="$ws/cx-codex task"; infix="$ws/fix-cc-thing"
git -C "$repo" worktree add -q -b bot-task "$bot" origin/main \
  && git -C "$repo" worktree add -q -b cx-task "$codex_task" \
  && git -C "$repo" worktree add -q -b infix "$infix" \
  && git -C "$repo" worktree add -q -b release "$ws/release-wt" origin/release \
  && git -C "$repo" worktree add -q --detach "$ws/detached" || exit 1
for w in "$bot" "$codex_task" "$infix" "$ws/release-wt" "$ws/detached"; do orca_knows "$w" linked; done
brun() { run "$1" "${2:-$bot}"; }

# The spelling a bot-dispatched worker used when the guard stopped it.
seen='git branch --show-current && git add -A && git commit -q -m "Load each course'"'"'s look as a chunk of its own" && git rev-parse --short HEAD'
check "bot worker: commit as a bot worker spelled it" allow "$(brun "$seen")"
check "task worktree cc-: the same commit denied" deny "$(run "$seen")"
check "task worktree cx-: the same commit denied" deny "$(brun "$seen" "$codex_task")"
check "bot worker: name containing cc- is not a task worktree" allow "$(brun 'git commit -m x' "$infix")"
check "bot worker: git commit" allow "$(brun 'git commit -m x')"
check "bot worker: dry-run probe" allow "$(brun 'git commit --dry-run -m probe')"
check "bot worker: cd into own then commit" allow "$(brun "cd \"$bot\" && git commit -m x")"
check "bot worker: git -C own commit" allow "$(brun "git -C \"$bot\" commit -m x")"
check "bot worker: from a subdirectory" allow "$(brun 'git commit -m x' "$bot/src")"
check "bot worker: cd main checkout then commit" deny "$(brun "cd \"$repo\" && git commit -m x")"
check "bot worker: cd .. then commit" deny "$(brun 'cd .. && git commit -m x')"
check "bot worker: bare cd then commit" deny "$(brun 'cd; git commit -m x')"
check "bot worker: git -C main checkout commit" deny "$(brun "git -C \"$repo\" commit -m x")"
check "bot worker: cd \$VAR then commit" deny "$(brun 'cd "$MAIN" && git commit -m x')"
check "bot worker: cd \$(...) then commit" deny "$(brun 'cd $(git rev-parse --show-toplevel) && git commit -m x')"
check "bot worker: git -C \$VAR commit" deny "$(brun 'git -C "$MAIN" commit -m x')"
check "bot worker: cd ~user then commit" deny "$(brun 'cd ~root && git commit -m x')"
check "bot worker: cd \$HOME path inside own" allow "$(brun 'cd "$HOME/../workspaces/my repo/vodyanoy" && git commit -m x')"
check "bot worker: commit message from a heredoc" allow "$(brun "$(printf 'git commit -m "$(cat <<%sEOF%s\nSubject\n\nBody naming git push origin main\nEOF\n)"' "'" "'")")"
check "bot worker: push --force after the refspec" deny "$(brun 'git push origin HEAD --force')"
check "unknown role, not a task worktree: commit denied" deny "$(run 'git commit -m x' "$tmp/liar")"
check "bot worker: switch then commit" deny "$(brun 'git switch -c other && git commit -m x')"
check "bot worker: checkout then commit" deny "$(brun 'git checkout release; git commit -m x')"
check "bot worker: commit through bash -c" deny "$(brun 'bash -c "git commit -m x"')"
check "bot worker: push through xargs" deny "$(brun 'echo origin | xargs git push')"
check "bot worker: a release branch that is not the base" allow "$(brun 'git commit -m x' "$ws/release-wt")"
check "bot worker: commit on a detached HEAD" deny "$(brun 'git commit -m x' "$ws/detached")"

check "bot worker: push origin HEAD" allow "$(brun 'git push origin HEAD')"
check "bot worker: push -u origin HEAD" allow "$(brun 'git push -u origin HEAD')"
git -C "$repo" worktree add -q -b 5umm3r/slash "$ws/slash" && orca_knows "$ws/slash" linked || exit 1
check "bot worker: push a branch with a slash" allow "$(brun 'git push -u origin 5umm3r/slash' "$ws/slash")"
check "bot worker: push HEAD:<slash branch>" allow "$(brun 'git push origin HEAD:5umm3r/slash' "$ws/slash")"
check "bot worker: Orca down, git fallback: commit" allow "$(ORCA_STUB=fail brun 'git commit -m x')"
check "bot worker: push --set-upstream origin <own>" allow "$(brun 'git push --set-upstream origin bot-task')"
check "bot worker: push origin HEAD:<own>" allow "$(brun 'git push origin HEAD:bot-task')"
check "bot worker: push origin HEAD:refs/heads/<own>" allow "$(brun 'git push origin HEAD:refs/heads/bot-task')"
check "bot worker: commit then push" allow "$(brun 'git add -A && git commit -m x && git push -u origin HEAD')"
check "bot worker: bare git push" deny "$(brun 'git push')"
check "bot worker: push without refspec" deny "$(brun 'git push origin')"
check "bot worker: push the base branch" deny "$(brun 'git push origin main')"
check "bot worker: push HEAD:main" deny "$(brun 'git push origin HEAD:main')"
check "bot worker: push HEAD:refs/heads/main" deny "$(brun 'git push origin HEAD:refs/heads/main')"
check "bot worker: push another branch" deny "$(brun 'git push origin other')"
check "bot worker: push two refspecs" deny "$(brun 'git push origin HEAD other')"
check "bot worker: push -f" deny "$(brun 'git push -f origin HEAD')"
check "bot worker: push -uf" deny "$(brun 'git push -uf origin HEAD')"
check "bot worker: push --force" deny "$(brun 'git push --force origin HEAD')"
check "bot worker: push --force-with-lease" deny "$(brun 'git push --force-with-lease origin HEAD')"
check "bot worker: push +HEAD" deny "$(brun 'git push origin +HEAD')"
check "bot worker: push deletes a branch" deny "$(brun 'git push origin :bot-task')"
check "bot worker: push --delete" deny "$(brun 'git push --delete origin bot-task')"
check "bot worker: push --all" deny "$(brun 'git push --all origin')"
check "bot worker: push --mirror" deny "$(brun 'git push --mirror origin')"
check "bot worker: merge" deny "$(brun 'git merge main')"
check "bot worker: rebase" deny "$(brun 'git rebase origin/main')"
check "bot worker: cherry-pick" deny "$(brun 'git cherry-pick abc')"
check "bot worker: gh pr merge" deny "$(brun 'gh pr merge 1')"
check "bot worker: other child rules still apply" deny "$(brun 'rm -rf /tmp/x')"
r=$(reason "$(brun 'git push')")
has "bot worker: push reason names the allowed form" "$r" "git push [-u] <remote> HEAD"
r=$(reason "$(run 'git commit -m x')")
has "task worktree: reason unchanged" "$r" "Child worktree sessions do not commit"
# The base branch comes from the base ref; when it cannot be determined, commit and push are denied.
export ORCA_STUB_BASE_REF=origin/release
check "bot worker: Orca base ref names the base branch" deny "$(brun 'git push origin HEAD:release')"
check "bot worker: main is not the base then" allow "$(brun 'git push origin HEAD:bot-task')"
check "bot worker: commit on the base branch" deny "$(brun 'git commit -m x' "$ws/release-wt")"
check "bot worker: push from the base branch" deny "$(brun 'git push origin HEAD' "$ws/release-wt")"
check "bot worker: a branch named like the main checkout's still denied" deny "$(brun 'git push origin HEAD:main')"
export ORCA_STUB_BASE_REF=origin/nowhere
check "bot worker: unknown base ref denies commit" deny "$(brun 'git commit -m x')"
has "bot worker: unknown base ref reason" "$(reason "$(brun 'git commit -m x')")" "base ref"
unset ORCA_STUB_BASE_REF

# --- heavy.commands: a child runs a listed heavy command only through orca-heavy.sh run
check "heavy: no setting, test suite allowed" allow "$(run 'sh tests/run_all.sh --long')"
printf '%s\n' '{"heavy":{"commands":["sh tests/run_all.sh","xcodebuild"]}}' > "$repo/.orca-dev-ops.json"
check "heavy: listed command denied" deny "$(run 'sh tests/run_all.sh --long')"
check "heavy: listed command in a pipeline denied" deny "$(run 'cd sub && xcodebuild -scheme App test | tail -20')"
r=$(reason "$(run 'sh tests/run_all.sh')")
has "heavy: reason names the command" "$r" '"sh tests/run_all.sh" is a heavy command'
has "heavy: reason gives the wrapper path" "$r" "sh \"$root/scripts/orca-heavy.sh\" run -- <the same command>"
check "heavy: wrapped allowed" allow "$(run "sh \"$root/scripts/orca-heavy.sh\" run -- sh tests/run_all.sh --long")"
check "heavy: wrapped without -- allowed" allow "$(run "sh '$root/scripts/orca-heavy.sh' run xcodebuild test")"
check "heavy: status of the wrapper is not a wrapper" deny "$(run "sh $root/scripts/orca-heavy.sh status; xcodebuild test")"
check "heavy: unlisted command allowed" allow "$(run 'sh tests/one.test.sh')"
check "heavy: wrapped, then an unwrapped one denied" deny "$(run "sh '$root/scripts/orca-heavy.sh' run -- true; xcodebuild test")"
check "heavy: wrapper run directly allowed" allow "$(run "'$root/scripts/orca-heavy.sh' run -- xcodebuild test")"
check "heavy: after env and cd allowed only wrapped" deny "$(run 'cd sub && CI=1 xcodebuild test')"
check "heavy: named in a worker_done body allowed" allow "$(run 'orca orchestration send --run r --type worker_done --body "Verification: sh tests/run_all.sh --long -> 120 passed"')"
check "heavy: named in an ask allowed" allow "$(run "orca orchestration ask --run r --question 'May I run xcodebuild test now?'")"
check "heavy: searched for allowed" allow "$(run 'grep -rn xcodebuild .')"
check "heavy: a longer word is another command" allow "$(run 'xcodebuild-helper --version')"
check "heavy: extra spaces still match" deny "$(run 'sh   tests/run_all.sh')"
check "heavy: master not limited" allow "$(run 'sh tests/run_all.sh' "$repo")"
printf '%s\n' '{"heavy":{"commands":["xcodebuild"]}}' > "$child/.orca-dev-ops.json"
check "heavy: a worktree copy does not loosen it" deny "$(run 'sh tests/run_all.sh')"
rm -f "$child/.orca-dev-ops.json"
printf '%s\n' '{"heavy":{"commands":"xcodebuild"}}' > "$repo/.orca-dev-ops.json"
check "heavy: invalid file, no heavy limit" allow "$(run 'xcodebuild test')"
rm -f "$repo/.orca-dev-ops.json"

# --- the master's small-change limits also cover file writes through Bash: a write the guard
# can see is denied before it runs (PreToolUse), the rest is counted after it (PostToolUse), and
# a turn that ends over the limits is stopped once (Stop).
bw="$tmp/bash repo"; mkdir -p "$bw/src" "$bw/docs"
for f in src/a.js src/x.js; do lines 30 > "$bw/$f"; done
lines 5 > "$bw/README.md"; lines 3 > "$bw/docs/index.txt"; printf '*.log\n' > "$bw/.gitignore"
marker "$bw"; new_repo "$bw"; orca_knows "$bw" main
bw_child="$tmp/workspaces/bw/cc-bw"; mkdir -p "$tmp/workspaces/bw"
git -C "$bw" worktree add -q -b cc-bw "$bw_child" && orca_knows "$bw_child" linked || exit 1
ln -s "$bw" "$tmp/bw-link"
bwd="$tmp/bash direct"; mkdir -p "$bwd/src"; lines 30 > "$bwd/src/x.js"; marker "$bwd"
printf '%s\n' '{"workflow":{"mode":"direct"}}' > "$bwd/.orca-dev-ops.json"
new_repo "$bwd"; orca_knows "$bwd" main
bwreset() { git -C "$1" reset -q --hard && git -C "$1" clean -qfd; }
# pre/post <cwd> <tool_use_id> <command>, stop <cwd> <session_id>: the hook's output.
pre() { jq -n --arg cwd "$1" --arg id "$2" --arg c "$3" '{hook_event_name:"PreToolUse",session_id:"s1",cwd:$cwd,tool_name:"Bash",tool_use_id:$id,tool_input:{command:$c}}' | sh "$guard"; }
# A command that exits non-zero gets PostToolUseFailure instead of PostToolUse.
post() { jq -n --arg cwd "$1" --arg id "$2" --arg c "$3" --arg ev "${4:-PostToolUse}" '{hook_event_name:$ev,session_id:"s1",cwd:$cwd,tool_name:"Bash",tool_use_id:$id,tool_input:{command:$c}}
  + if $ev == "PostToolUse" then {tool_response:{stdout:"",stderr:"",interrupted:false}} else {error:"Exit code 1"} end' | sh "$guard"; }
stop() { jq -n --arg cwd "$1" --arg s "$2" '{hook_event_name:"Stop",session_id:$s,cwd:$cwd,stop_hook_active:false}' | sh "$guard"; }
# cycle <cwd> <command>: PreToolUse; when it allows, the command really runs in <cwd> and
# PostToolUse follows. Prints "deny", or what PostToolUse printed ("" when silent).
n_id=0
cycle() {
  n_id=$((n_id + 1)); o=$(pre "$1" "toolu_$n_id" "$2")
  if printf '%s' "$o" | grep -q '"deny"'; then echo deny; return; fi
  [ -z "$o" ] || { echo "unexpected pre output: $o"; return; }
  if (cd "$1" && sh -c "$2") >/dev/null 2>&1; then post "$1" "toolu_$n_id" "$2"
  else post "$1" "toolu_$n_id" "$2" PostToolUseFailure; fi
}
# bcheck <name> <deny|allow> <cwd> <command>: PreToolUse alone.
bcheck() { check "$1" "$2" "$(jq -n --arg cwd "$3" --arg c "$4" '{hook_event_name:"PreToolUse",cwd:$cwd,tool_name:"Bash",tool_use_id:"toolu_b",tool_input:{command:$c}}')"; }
told() { printf '%s' "$1" | jq -r '.reason // .hookSpecificOutput.additionalContext // empty' 2>/dev/null; }
blocks() { printf '%s' "$1" | jq -e '.decision == "block"' >/dev/null 2>&1 && echo yes || echo no; }

# A: a write the guard cannot see beforehand (a computed path) is counted afterwards.
big_py=$(printf "python3 - <<'EOF'\nimport os\np = os.path.join('src', 'big' + '.js')\nwith open(p, 'w') as f:\n    f.write('x\\\\n' * 100)\nEOF")
if command -v python3 >/dev/null 2>&1; then
  out=$(cycle "$bw" "$big_py")
  result "bash A: python heredoc over the limit is reported" yes "$(blocks "$out")"
  r=$(told "$out")
  has "bash A: report names the file" "$r" "src/big.js"
  has "bash A: report gives the total and the limit" "$r" "1 file(s) and 100 changed line(s); the limit is 2 file(s) and 20 line(s)"
  has "bash A: report says to move it to a child" "$r" "child worktree"
  has "bash A: report names git stash" "$r" "git stash"
  has "bash A: report says nothing was reverted" "$r" "not reverted"
  result "bash A: the file was written (not reverted)" yes "$([ -f "$bw/src/big.js" ] && echo yes)"
  result "bash A: no state file is left" "" "$(ls "$bw/.git/orca-guard" 2>/dev/null | grep '^bash-')"
  # Already over the limit: a command that adds nothing says nothing; one that adds more does.
  result "bash A: over the limit, a read-only command is silent" "" "$(cycle "$bw" 'git status --short')"
  result "bash A: over the limit, more lines are reported" yes "$(blocks "$(cycle "$bw" "$(printf "python3 -c \"import os; open(os.path.join('src','big.js'),'a').write('y\\\\n')\"")")")"
  bwreset "$bw"
  # A failing command still gets counted.
  out=$(cycle "$bw" "$big_py
false")
  result "bash A: a write followed by a failure is reported (PostToolUseFailure)" yes "$(printf '%s' "$out" | jq -e '.hookSpecificOutput.hookEventName == "PostToolUseFailure" and (.hookSpecificOutput.additionalContext | test("src/big.js"))' >/dev/null 2>&1 && echo yes || echo no)"
  bwreset "$bw"
  # Documentation through Bash: not counted, at any size.
  doc_py=$(printf "python3 - <<'EOF'\nopen('docs/big.txt', 'w').write('x\\\\n' * 100)\nopen('README.md', 'a').write('y\\\\n' * 100)\nEOF")
  result "bash A: python heredoc into docs/ and *.md is silent" "" "$(cycle "$bw" "$doc_py")"
  result "bash A: docs were written" yes "$([ -s "$bw/docs/big.txt" ] && echo yes)"
  bwreset "$bw"
  # A gitignored file is not counted.
  result "bash A: a gitignored file is silent" "" "$(cycle "$bw" "$(printf "python3 -c \"import os; open(os.path.join('src','build'+'.log'),'w').write('x\\\\n'*100)\"")")"
  bwreset "$bw"
  # A commit in the same command does not hide the write when the change stays uncommitted.
  result "bash A: an empty commit before the write is still reported" yes "$(blocks "$(cycle "$bw" "git commit -q --allow-empty -m x && $big_py")")"
  bwreset "$bw"
else
  echo "SKIP bash A: python3 is missing"
fi

# HEAD moves: a fast-forward of a large change is not an uncommitted change.
git -C "$bw" switch -q -c big && lines 300 > "$bw/src/merged.js" && lines 300 > "$bw/src/merged2.js" \
  && git -C "$bw" add -A && git -C "$bw" commit -q -m big && git -C "$bw" switch -q main || exit 1
# An over-limit untracked file stays in the tree: silence proves the merged files are not counted.
lines 100 > "$bw/src/pending.js"
result "bash A: git merge --ff-only of a large change is silent" "" "$(cycle "$bw" 'git merge -q --ff-only big')"
result "bash A: PostToolUse without a PreToolUse snapshot is silent, over the limit" "" "$(post "$bw" toolu_none 'true')"
rm -f "$bw/src/pending.js"
result "bash A: the merge happened" yes "$([ -f "$bw/src/merged.js" ] && echo yes)"
git -C "$bw" switch -q big && git -C "$bw" switch -q main
result "bash A: switch is silent" "" "$(cycle "$bw" 'git switch -q big && git switch -q main')"
lines 100 > "$bw/src/c.js"
result "bash A: committing an over-limit change is silent" "" "$(cycle "$bw" 'git add -A && git commit -q -m c')"

# B: a write the guard can see in the command is denied before it runs.
bcheck "bash B: sed -i src/x.js" deny "$bw" "sed -i '' 's/line/x/' src/x.js"
bcheck "bash B: sed -i (GNU) src/x.js" deny "$bw" "sed -i 's/line/x/' src/x.js"
bcheck "bash B: sed -i.bak -e src/x.js" deny "$bw" "sed -i.bak -e 's/line/x/' src/x.js"
bcheck "bash B: sed -i README.md" allow "$bw" "sed -i '' 's/line/x/' README.md"
bcheck "bash B: sed -i docs file" allow "$bw" "sed -i '' 's/a/b/' docs/missing.txt"
bcheck "bash B: sed without -i" allow "$bw" "sed 's/line/x/' src/x.js"
bcheck "bash B: perl -pi -e src/x.js" deny "$bw" "perl -pi -e 's/line/x/' src/x.js"
bcheck "bash B: echo x > src/x.js" deny "$bw" 'echo x > src/x.js'
bcheck "bash B: echo x >src/new.js" deny "$bw" 'echo x >src/new.js'
bcheck "bash B: echo x >> src/x.js" deny "$bw" 'echo x >> src/x.js'
bcheck "bash B: printf 1> src/x.js" deny "$bw" 'printf x 1> src/x.js'
bcheck "bash B: absolute path with a space" deny "$bw" "echo x > \"$bw/src/x.js\""
bcheck "bash B: through a symlink" deny "$bw" "echo x > '$tmp/bw-link/src/x.js'"
bcheck "bash B: ~ path" deny "$bw" "echo x > ~/'../bash repo/src/x.js'"
bcheck "bash B: \$HOME path" deny "$bw" 'echo x > "$HOME/../bash repo/src/x.js"'
bcheck "bash B: line continuation" deny "$bw" "echo x > ${cont}src/x.js"
bcheck "bash B: from a subdirectory" deny "$bw/src" 'echo x > x.js'
bcheck "bash B: cat > src heredoc" deny "$bw" "$(printf "cat > src/new.js <<'EOF'\nconst a = 1\nEOF")"
bcheck "bash B: tee src/x.js" deny "$bw" 'echo x | tee -a src/x.js'
bcheck "bash B: cp to src" deny "$bw" 'cp README.md src/z.js'
bcheck "bash B: cp into the src directory" deny "$bw" "cp \"$tmp/scratch/n.js\" src/"
bcheck "bash B: mv to src" deny "$bw" "mv \"$tmp/scratch/n.js\" src/n.js"
bcheck "bash B: install -m to src" deny "$bw" "install -m 644 \"$tmp/scratch/n.js\" src/n.js"
bcheck "bash B: python -c open w" deny "$bw" "python3 -c \"open('src/y.js', 'w').write('x')\""
bcheck "bash B: python heredoc write_text" deny "$bw" "$(printf "python3 - <<'EOF'\nfrom pathlib import Path\nPath('src/y.py').write_text('x')\nEOF")"
bcheck "bash B: node -e writeFileSync" deny "$bw" "node -e \"require('fs').writeFileSync('src/y.js', 'x')\""
bcheck "bash B: ruby -e File.write" deny "$bw" "ruby -e \"File.write('src/y.rb', 'x')\""
bcheck "bash B: python reading src, writing scratch" allow "$bw" "python3 -c \"print(open('src/x.js').read()); open('$tmp/scratch/o.txt', 'w')\""
bcheck "bash B: python writing docs" allow "$bw" "python3 -c \"open('docs/o.txt', 'w').write('x')\""
printf 'diff --git a/src/x.js b/src/x.js\n--- a/src/x.js\n+++ b/src/x.js\n@@ -1 +1 @@\n-line 1\n+x\n' > "$tmp/scratch/src.patch"
printf 'diff --git a/docs/a.txt b/docs/a.txt\nnew file mode 100644\n--- /dev/null\n+++ b/docs/a.txt\n@@ -0,0 +1 @@\n+x\n' > "$tmp/scratch/doc.patch"
bcheck "bash B: git apply of a src patch" deny "$bw" "git apply \"$tmp/scratch/src.patch\""
bcheck "bash B: patch -p1 < src patch" deny "$bw" "patch -p1 < \"$tmp/scratch/src.patch\""
bcheck "bash B: git apply from standard input" deny "$bw" "git diff other | git apply"
bcheck "bash B: git apply of a docs patch" allow "$bw" "git apply \"$tmp/scratch/doc.patch\""
bcheck "bash B: git apply --check" allow "$bw" "git apply --check \"$tmp/scratch/src.patch\""
bcheck "bash B: git -C scratch apply" allow "$bw" "git -C \"$tmp/scratch\" apply src.patch"
r=$(reason "$(jq -n --arg cwd "$bw" '{cwd:$cwd,tool_name:"Bash",tool_input:{command:"echo x > src/x.js"}}')")
has "bash B: reason names the target" "$r" "src/x.js"
has "bash B: reason is the Edit limit message" "$r" "Implementation happens in a child worktree (orca worktree create). This main checkout allows documentation"
has "bash B: reason says to use Edit for a small fix" "$r" "use Edit"
# Not a write into a non-documentation file of this checkout.
bcheck "bash B: quoted > in a grep pattern" allow "$bw" "grep -n '>' src/a.js"
bcheck "bash B: quoted > in an echo" allow "$bw" 'echo "a > src/x.js"'
bcheck "bash B: perl -Ilib -ne reads src" allow "$bw" "perl -Ilib -ne 'print' src/a.js"
bcheck "bash B: perl -M -e reads src" allow "$bw" "perl -MList::Util=sum -e 'print 1' src/a.js"
bcheck "bash B: arithmetic (( n > 3 ))" allow "$bw" 'n=5; if (( n > 3 )); then echo big; fi'
bcheck "bash B: \$(( 1 > 2 ))" allow "$bw" 'echo $((1>2))'
bcheck "bash B: [[ a > b ]]" allow "$bw" '[[ b > a ]] && echo yes'
bcheck "bash B: 2>/dev/null" allow "$bw" 'ls src 2>/dev/null'
bcheck "bash B: >&2" allow "$bw" 'echo x >&2'
bcheck "bash B: 2>&1 | tail" allow "$bw" 'sh tests/x.sh 2>&1 | tail -5'
bcheck "bash B: scratch target" allow "$bw" "echo x > \"$tmp/scratch/out.js\""
bcheck "bash B: /tmp target" allow "$bw" 'echo x > /tmp/orca-guard-test.js'
bcheck "bash B: cd to scratch first" allow "$bw" "cd \"$tmp/scratch\" && echo x > out.js"
bcheck "bash B: gitignored target" allow "$bw" 'npm test 2>&1 | tee test.log'
bcheck "bash B: docs target" allow "$bw" 'echo x > docs/note.txt'
bcheck "bash B: *.md target" allow "$bw" 'echo x >> src/NOTES.md'
bcheck "bash B: unresolvable \$VAR target" allow "$bw" 'echo x > "$OUT/x.js"'
bcheck "bash B: cp out of the checkout" allow "$bw" "cp src/a.js \"$tmp/scratch/\""
bcheck "bash B: heredoc body naming a redirect" allow "$bw" "$(printf "cat > \"$tmp/scratch/r.txt\" <<'EOF'\necho x > src/x.js\nEOF")"

# The child and workflow.mode direct: unchanged, nothing is stopped or reported.
for c in "sed -i '' 's/line/x/' src/x.js" 'echo x > src/x.js'; do
  bcheck "bash child: $c" allow "$bw_child" "$c"
  bcheck "bash direct: $c" allow "$bwd" "$c"
done
if command -v python3 >/dev/null 2>&1; then
  result "bash child: python heredoc over the limit is silent" "" "$(cycle "$bw_child" "$big_py")"
  result "bash child: Stop is silent" "" "$(stop "$bw_child" s-child)"
  result "bash direct: python heredoc over the limit is silent" "" "$(cycle "$bwd" "$big_py")"
  result "bash direct: Stop is silent" "" "$(stop "$bwd" s-direct)"
  bwreset "$bw_child"; bwreset "$bwd"
fi

# workflow.mode auto: while no task worktree exists nothing is reported after a command, and a
# turn that ends over the limits asks once per state for a Direct-Reason trailer; while one exists,
# the worktree-mode report and Stop apply.
bwa="$tmp/bash auto"; mkdir -p "$bwa/src"; lines 30 > "$bwa/src/x.js"; marker "$bwa"
printf '%s\n' '{"workflow":{"mode":"auto"}}' > "$bwa/.orca-dev-ops.json"
new_repo "$bwa"; orca_knows "$bwa" main
if command -v python3 >/dev/null 2>&1; then
  result "bash auto, no child: python heredoc over the limit is silent" "" "$(cycle "$bwa" "$big_py")"
  out=$(stop "$bwa" s-auto)
  result "auto stop, no child: blocks once" yes "$(blocks "$out")"
  has "auto stop: asks for the trailer" "$(told "$out")" "Direct-Reason:"
  has "auto stop: names the file" "$(told "$out")" "src/big.js"
  result "auto stop, same state: silent" "" "$(stop "$bwa" s-auto)"
  lines 5 >> "$bwa/src/big.js"
  result "auto stop, grown: blocks again" yes "$(blocks "$(stop "$bwa" s-auto)")"
  bwreset "$bwa"
  result "auto stop, within the limits: silent" "" "$(stop "$bwa" s-auto2)"
  # The once-per-state reminder follows the mode: a task worktree created (or removed) over the
  # same change gets the other reminder.
  lines 100 > "$bwa/src/big.js"
  has "auto stop, mode switch: Direct-Reason first" "$(told "$(stop "$bwa" s-mode)")" "Direct-Reason:"
  git -C "$bwa" worktree add -q -b cc-bwa-m "$tmp/workspaces/bwa-m" && orca_knows "$tmp/workspaces/bwa-m" linked || exit 1
  out=$(stop "$bwa" s-mode)
  result "auto stop, a child appears over the same change: blocks again" yes "$(blocks "$out")"
  lacks "auto stop, a child appears: worktree-mode message" "$(told "$out")" "Direct-Reason:"
  git -C "$bwa" worktree remove --force "$tmp/workspaces/bwa-m" || exit 1
  has "auto stop, the child is gone: Direct-Reason again" "$(told "$(stop "$bwa" s-mode)")" "Direct-Reason:"
  bwreset "$bwa"
  bwa_child="$tmp/workspaces/bwa/cc-bwa"; mkdir -p "$tmp/workspaces/bwa"
  git -C "$bwa" worktree add -q -b cc-bwa "$bwa_child" && orca_knows "$bwa_child" linked || exit 1
  out=$(cycle "$bwa" "$big_py")
  result "bash auto, child: reported" yes "$(blocks "$out")"
  out=$(stop "$bwa" s-auto3)
  result "auto stop, child: blocks" yes "$(blocks "$out")"
  lacks "auto stop, child: worktree-mode message" "$(told "$out")" "Direct-Reason:"
  has "auto stop, child: offers moving it to a child" "$(told "$out")" "move it to a child worktree"
  bwreset "$bwa"
fi

# C: a turn that ends over the limits is stopped once per state.
bwreset "$bw"
result "bash C: within the limits, Stop is silent" "" "$(stop "$bw" s-stop)"
lines 100 > "$bw/src/stop.js"
out=$(stop "$bw" s-stop)
result "bash C: over the limits, Stop blocks" yes "$(blocks "$out")"
r=$(told "$out")
has "bash C: names the file" "$r" "src/stop.js"
has "bash C: offers moving it to a child" "$r" "child worktree"
has "bash C: offers asking the user" "$r" "ask the user"
result "bash C: the same state, the second Stop passes" "" "$(stop "$bw" s-stop)"
result "bash C: another session is told once too" yes "$(blocks "$(stop "$bw" s-other)")"
lines 50 >> "$bw/src/stop.js"
result "bash C: a changed state is told again" yes "$(blocks "$(stop "$bw" s-stop)")"
result "bash C: and passes after that" "" "$(stop "$bw" s-stop)"
has "bash C: someone else's change goes to the user" "$(told "$(stop "$bw" s-third)")" "ask the user instead of setting it aside"
lines 200 > "$bw/docs/big.txt"; rm -f "$bw/src/stop.js"
result "bash C: documentation only, Stop is silent" "" "$(stop "$bw" s-stop)"
# What orca-init writes (.codex/hooks/, .codex/hooks.json, .orca-dev-ops.json) is not counted
# for Bash or Stop, even though it is not documentation.
bwreset "$bw"
init_sh=$(printf 'mkdir -p .codex/hooks && for f in orca-launch-gate.sh orca-lib.sh; do awk %s > .codex/hooks/$f; done && awk %s > .codex/hooks.json && awk %s > .orca-dev-ops.json' \
  "'BEGIN { for (i = 1; i <= 300; i++) print \"x\" i }'" "'BEGIN { for (i = 1; i <= 40; i++) print i }'" "'BEGIN { print \"{}\" }'")
printf '%s\n' "$init_sh" > "$tmp/scratch/fake-init.sh"
result "orca-init output: a script writing it is silent" "" "$(cycle "$bw" "sh \"$tmp/scratch/fake-init.sh\"")"
result "orca-init output: the files were written" yes "$([ -s "$bw/.codex/hooks/orca-lib.sh" ] && [ -s "$bw/.orca-dev-ops.json" ] && echo yes)"
result "orca-init output: Stop is silent" "" "$(stop "$bw" s-init)"
bcheck "orca-init output: echo > .orca-dev-ops.json" allow "$bw" "echo '{}' > .orca-dev-ops.json"
bcheck "orca-init output: cp to .codex/hooks/" allow "$bw" "cp \"$tmp/scratch/n.js\" .codex/hooks/x.sh"
bcheck "orca-init output: other .codex files still count" deny "$bw" "echo x > .codex/config.toml"
lines 100 > "$bw/src/after-init.js"
r=$(told "$(stop "$bw" s-init)")
has "orca-init output: Stop still counts other files" "$r" "src/after-init.js"
lacks "orca-init output: Stop does not list orca-init files" "$r" ".codex/hooks"
lacks "orca-init output: Stop does not list the settings" "$r" ".orca-dev-ops.json"
rm -f "$bw/src/after-init.js"
# The master's Edit does not count them either, as existing changes or as the edited file.
check "orca-init output present: Edit 1 line of src" allow "$(edit_in "$bw" "$bw/src/a.js" 1)"
check "orca-init output present: Edit 20 lines of src" allow "$(edit_in "$bw" "$bw/src/a.js" 20)"
check "orca-init output present: Edit 21 lines of src still denied" deny "$(edit_in "$bw" "$bw/src/a.js" 21)"
check "orca-init output: Edit 30 lines of .codex/hooks/orca-lib.sh" allow "$(edit_in "$bw" "$bw/.codex/hooks/orca-lib.sh" 30)"
check "orca-init output: Edit 30 lines of .orca-dev-ops.json" allow "$(edit_in "$bw" "$bw/.orca-dev-ops.json" 30)"
check "orca-init output: Write .orca-dev-ops.json still denied" deny "$(write "$bw/.orca-dev-ops.json" "$bw")"
check "orca-init output: Edit 30 lines of another .codex file denied" deny "$(edit_in "$bw" "$bw/.codex/config.toml" 30)"
bwreset "$bw"

# A binary file counts as over the line limit, for Stop and for the master's Edit alike.
bwreset "$bw"
printf 'a\000b\n' > "$bw/src/blob.bin"
result "bash C: an untracked binary file stops the turn" yes "$(blocks "$(stop "$bw" s-bin)")"
check "bash: Edit 1 line with an untracked binary present" deny "$(edit_in "$bw" "$bw/src/a.js" 1)"
bwreset "$bw"
check "bash: Edit 1 line on a clean tree" allow "$(edit_in "$bw" "$bw/src/a.js" 1)"

# The guard is registered for the events it handles.
pj="$root/.claude-plugin/plugin.json"
for ev in PreToolUse PostToolUse PostToolUseFailure Stop; do
  result "registration: $ev runs orca-role-guard.sh" yes "$(jq -e --arg ev "$ev" '[.hooks[$ev][] | select($ev == "Stop" or (.matcher | split("|") | index("Bash"))) | .hooks[].command | select(test("orca-role-guard.sh"))] | length == 1' "$pj" >/dev/null && echo yes || echo no)"
done

exit "$fail"
