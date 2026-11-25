#!/bin/sh
# PreToolUse guard: master plans, reviews, commits and pushes; child worktrees only implement.
# In workflow mode direct (.orca-dev-ops.json), the master also implements in its own main
# checkout without edit limits and creates no task worktrees; the child rules do not change.
# Misoperation prevention by string and path matching, not a sandbox. It applies to Claude
# sessions only; Codex is limited by its own sandbox flags and the AGENTS.md rules.
. "$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)/orca-lib.sh"
input=$(cat)
cwd=$(printf '%s' "$input" | jq -r '.cwd // empty')
tool=$(printf '%s' "$input" | jq -r '.tool_name // empty')
role=$(orca_role "$cwd")
# Out of scope: this repository did not opt into the Orca worktree rules.
[ "$role" = none ] && exit 0

unknown="The Orca role of this session could not be determined: Orca did not identify this checkout and git could not tell the main checkout from a linked worktree, or the two disagreed. Edits and mutating commands are blocked until the role is known. Start Orca, or run the session inside the right checkout (the main checkout for the coordinator, the task worktree for a worker)."
deny() {
  jq -n --arg r "[orca-guard] $1" '{hookSpecificOutput:{hookEventName:"PreToolUse",permissionDecision:"deny",permissionDecisionReason:$r}}'
  exit 0
}
# Deny for the child rules; an unknown role gets the same denies with the role explanation first.
cdeny() { [ "$role" = unknown ] && deny "$unknown Blocked: $1"; deny "$1"; }
# Matches a git subcommand ($1, an ERE over the words from the subcommand on, joined by spaces):
# a word `git` (or a path ending in /git) with an optional -C <path>, anywhere in a simple
# command, so `xargs git push` counts too. A quoted argument is one word, so a message body or a
# grep pattern that names `git commit` is not a git command. The string after `sh -c` (bash,
# zsh, dash; -lc too) is a command, so it is searched as text.
git_sub() {
  commands | PAT="$1" awk 'BEGIN { FS = sprintf("%c", 31); p = ENVIRON["PAT"]
      re = "^(" p ")([[:space:]]|$)"
      raw = "(^|[;&|(`[:space:]])git([[:space:]]+-C[[:space:]]+[^[:space:]]+)?[[:space:]]+(" p ")([[:space:]]|$)" }
    { for (i = 1; i <= NF; i++) {
        w = $i; sub(/.*\//, "", w)
        if (w == "git") {
          j = i + 1; if ($j == "-C") j += 2
          s = $j; for (k = j + 1; k <= NF; k++) s = s " " $k
          if (j <= NF && s ~ re) { found = 1; exit }
        }
        if (w ~ /^(sh|bash|zsh|dash)$/ && $(i + 1) ~ /^-[A-Za-z]*c[A-Za-z]*$/ && $(i + 2) ~ raw) { found = 1; exit }
      } }
    END { exit !found }'
}
# Matches a command at a command boundary.
cmd_has() { printf '%s' "$cmd" | grep -Eq "(^|[;&|(\`[:space:]])($1)([[:space:]]|\$)"; }
# Subcommands given to every `orca <group>` in the command, one per line (empty line: none).
orca_subs() {
  printf '%s' "$cmd" | grep -Eo "(^|[;&|(\`[:space:]/])orca[[:space:]]+$1([[:space:]]+[^[:space:];&|)]+)?" \
    | sed -E "s/.*orca[[:space:]]+$1[[:space:]]*//"
}
# Drops here-document bodies: the shell feeds them to a command as input and never runs them, and
# a report written with `cat > file <<EOF` may name a denied command. An unquoted delimiter's body
# keeps its $(...) and `...` substitutions, one per line, since the shell runs those. A `<<`
# counts only outside quotes and before a delimiter that starts with a letter, _ or a quote
# (not `<<<` or a shift such as $((1<<2))).
strip_heredocs() {
  awk 'BEGIN { q = ""; nd = 0; body = 0 }
    # Prints the substitutions in an unquoted body line; d and bt carry across its lines.
    function subs(s,   i, c, out) {
      out = ""
      for (i = 1; i <= length(s); i++) {
        c = substr(s, i, 1)
        if (c == "\\") { if (d || bt) out = out c substr(s, i + 1, 1); i++; continue }
        if (bt) { if (c == "`") { bt = 0; print out; out = "" } else out = out c; continue }
        if (d) {
          if (c == "(") d++
          else if (c == ")" && !--d) { print out; out = ""; continue }
          out = out c; continue
        }
        if (c == "$" && substr(s, i + 1, 1) == "(") { d = 1; i++; continue }
        if (c == "`") bt = 1
      }
      if (out != "") print out
    }
    {
      if (body) {
        t = $0; if (strip[cur]) sub(/^\t+/, "", t)
        if (t == delim[cur]) { if (++cur > nd) { body = 0; nd = 0 }; d = 0; bt = 0; next }
        if (!quoted[cur]) subs($0)
        next
      }
      for (i = 1; i <= length($0); i++) {
        c = substr($0, i, 1)
        if (q == "\047") { if (c == q) q = ""; continue }
        if (c == "\\") { i++; continue }
        if (q == "\"") { if (c == q) q = ""; continue }
        if (c == "\047" || c == "\"") { q = c; continue }
        if (c != "<" || substr($0, i + 1, 1) != "<") continue
        if (substr($0, i + 2, 1) == "<") { i += 2; continue }
        j = i + 2; s = 0
        if (substr($0, j, 1) == "-") { s = 1; j++ }
        while (substr($0, j, 1) ~ /[ \t]/) j++
        if (substr($0, j, 1) !~ /[A-Za-z_\047"\\]/) { i = j - 1; continue }
        w = ""; qd = 0
        while (j <= length($0)) {
          c = substr($0, j, 1)
          if (c ~ /[ \t;&|()<>]/) break
          if (c == "\047" || c == "\"") {
            k = index(substr($0, j + 1), c); if (!k) k = length($0) - j + 1
            w = w substr($0, j + 1, k - 1); j += k + 1; qd = 1; continue
          }
          if (c == "\\") { w = w substr($0, j + 1, 1); j += 2; qd = 1; continue }
          w = w c; j++
        }
        nd++; delim[nd] = w; quoted[nd] = qd; strip[nd] = s
        i = j - 1
      }
      print
      if (nd && q == "") { body = 1; cur = 1; d = 0; bt = 0 }
    }'
}
# Joins backslash-newline line continuations outside single quotes, as the shell does, so
# every later check sees `rm -rf \<newline>/x` as `rm -rf /x`.
join_lines() {
  awk 'BEGIN { q = "" }
    { out = ""; cont = 0
      for (i = 1; i <= length($0); i++) {
        c = substr($0, i, 1)
        if (q == "\047") { if (c == q) q = ""; out = out c; continue }
        if (c == "\\") { if (i == length($0)) { cont = 1; break }; out = out c substr($0, i + 1, 1); i++; continue }
        if (q == "\"") { if (c == q) q = ""; out = out c; continue }
        if (c == "\047" || c == "\"") q = c
        out = out c
      }
      printf "%s%s", out, (cont ? "" : "\n")
    }'
}
# The simple commands in $cmd, one per line, words separated by \037, with quotes and
# backslashes resolved (no expansion). Splits on ; & | ( ) ` and unquoted newlines; a quoted
# newline is kept as \036, so a word never spans two output lines.
commands() {
  printf '%s\n' "$cmd" | awk 'BEGIN { US = sprintf("%c", 31); q = "" }
    function word() { if (inw) { out = out (n++ ? US : "") w; w = ""; inw = 0 } }
    function flush() { word(); if (n) print out; out = ""; n = 0 }
    { for (i = 1; i <= length($0); i++) {
        c = substr($0, i, 1)
        if (q != "") {
          if (c == q) q = ""
          else if (c == "\\" && q == "\"" && i < length($0)) { i++; w = w substr($0, i, 1) }
          else w = w c
          continue
        }
        if (c == "\047" || c == "\"") { q = c; inw = 1; continue }
        if (c == "\\") { if (i < length($0)) { i++; w = w substr($0, i, 1) }; inw = 1; continue }
        if (c == " " || c == "\t") { word(); continue }
        if (index(";&|()`", c)) { flush(); continue }
        w = w c; inw = 1
      }
      if (q == "") flush(); else w = w "\036"
    }
    END { flush() }'
}
# Word index i of the command name after assignments, `{`, `!`, and wrappers such as sudo or
# env with their options (and the separate argument of an option that takes one; `--` ends a
# wrapper's options); w is its basename.
skip_prefix='i = 1
  while (i <= NF) {
    if ($i ~ /^[A-Za-z_][A-Za-z0-9_]*=/ || $i ~ /^(\{|!)$/) { i++; continue }
    if ($i !~ /^(sudo|command|env|nohup|time|exec)$/) break
    p = $i; i++
    while (i <= NF && $i ~ /^-/) {
      if ($i == "--") { i++; break }
      if ((p == "sudo" && $i ~ /^-[ugpCDhrtTUR]$/) || (p == "env" && $i ~ /^(-[uCSP]|--(unset|chdir|split-string))$/) || (p == "exec" && $i == "-a") || (p == "time" && $i ~ /^-[of]$/)) i++
      i++
    }
  }
  w = $i; sub(/.*\//, "", w)'
# Targets of every `rm` that has -r, -R, -f, --recursive, or --force, one per line.
rm_targets() {
  commands | awk "BEGIN { FS = sprintf(\"%c\", 31) } { $skip_prefix"'
    if (w != "rm") next
    force = 0; n = 0; opts = 1
    for (i++; i <= NF; i++) {
      t = $i
      if (opts && t == "--") { opts = 0; continue }
      if (opts && t ~ /^--(recursive|force)$/) { force = 1; continue }
      if (opts && t ~ /^-[A-Za-z]+$/) { if (t ~ /[rRf]/) force = 1; continue }
      if (opts && t ~ /^-/) continue
      a[++n] = t
    }
    if (force) for (i = 1; i <= n; i++) print a[i]
  }'
}
# "<subcommand><TAB><path>" for every `git -C <path> <subcommand>`.
git_c() {
  commands | awk "BEGIN { FS = sprintf(\"%c\", 31) } { $skip_prefix"'
    if (w == "git" && $(i + 1) == "-C" && i + 2 <= NF) print $(i + 3) "\t" $(i + 2)
  }'
}
# heavy_hit: the first heavy.commands entry (newline-separated in $HEAVY) that a command segment
# starts with, compared word by word after the prefix words (env assignments, sudo, env, ...).
# A segment that runs orca-heavy.sh run (directly or through sh/bash/zsh) is wrapped and skipped,
# and an entry inside a quoted argument (a message body, a grep pattern) is not a segment start.
heavy_hit() {
  commands | awk "BEGIN { FS = sprintf(\"%c\", 31); ne = split(ENVIRON[\"HEAVY\"], E, \"\\n\") } { $skip_prefix"'
    if (i > NF) next
    j = i
    if (w ~ /^(sh|bash|zsh|dash)$/) { v = $(i + 1); sub(/.*\//, "", v); if (v == "orca-heavy.sh") j = i + 1 }
    v = $j; sub(/.*\//, "", v)
    if (v == "orca-heavy.sh" && $(j + 1) == "run") next
    line = $i; for (k = i + 1; k <= NF; k++) line = line " " $k
    for (e = 1; e <= ne; e++) {
      x = E[e]; gsub(/^[ \t]+|[ \t]+$/, "", x); gsub(/[ \t]+/, " ", x)
      if (x != "" && (line == x || substr(line, 1, length(x) + 1) == x " ")) { print E[e]; exit }
    }
  }'
}
# True when physical path $1 is inside the own worktree; $2 = root also accepts the worktree root itself.
in_own() { [ -n "$own" ] && orca_under "$1" "$own" && { [ "$2" = root ] || [ "$1" != "$own" ]; }; }
# bounded <seconds> <command...>: runs the command, cut off after <seconds> where timeout(1),
# gtimeout, or perl can do it (stock macOS has only perl).
bounded() {
  _s=$1; shift
  if command -v timeout >/dev/null 2>&1; then timeout "$_s" "$@"
  elif command -v gtimeout >/dev/null 2>&1; then gtimeout "$_s" "$@"
  elif command -v perl >/dev/null 2>&1; then perl -e 'alarm shift; exec @ARGV' "$_s" "$@"
  else "$@"
  fi
}
# bot_vcs_reason: for a linked worktree that is not an orca-dev-ops task worktree, prints why the
# git commit / git push in $cmd is not allowed, or nothing when it is. Allowed: git commit on the
# own branch, and git push <remote> with exactly one refspec that names the own branch
# (HEAD, <branch>, HEAD:<branch>, with refs/heads/ optional), each run directly (not through
# sh -c or xargs) in this worktree. The own branch must not be the base branch. Default deny:
# anything not recognized as one of these forms is refused.
bot_vcs_reason() {
  form="Allowed in this worktree: git commit on its own branch, and git push [-u] <remote> HEAD (or <remote> <own branch>, HEAD:<own branch>), each run directly in this worktree, not through sh -c or xargs. Never push to, merge into, or rebase the base branch, and never force-push."
  if git_sub 'checkout|switch'; then
    echo "Blocked git commit/push in the same command as git checkout/switch: the guard checks the branch before the command runs. Run them separately. $form"; return
  fi
  branch=$(git -C "$own" symbolic-ref --short -q HEAD 2>/dev/null) || branch=
  [ -n "$branch" ] || { echo "Blocked git commit/push on a detached HEAD. $form"; return; }
  # Bounded well inside the hook's 10 s timeout, after orca_role's own Orca call.
  base_err=$(mktemp 2>/dev/null) || base_err=/dev/null
  base=$(bounded 4 sh "$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)/scripts/orca-base-ref.sh" "$own" 2>"$base_err") || base=
  err=$(head -n 1 "$base_err" 2>/dev/null); [ "$base_err" = /dev/null ] || rm -f "$base_err"
  [ -n "$base" ] || { echo "Blocked git commit/push: the base ref of this repository could not be determined${err:+ ($err)}, so the guard cannot tell the base branch from this worktree's branch. Ask whoever dispatched you."; return; }
  if git -C "$own" rev-parse --verify -q "refs/remotes/$base" >/dev/null 2>&1; then base_branch=${base#*/}; else base_branch=$base; fi
  main_branch=$(git -C "$(orca_main_checkout "$own")" symbolic-ref --short -q HEAD 2>/dev/null) || main_branch=
  if [ "$branch" = "$base_branch" ] || [ "$branch" = "$main_branch" ]; then
    echo "Blocked git commit/push: this worktree is on $branch, the base branch ($base) or the branch of the main checkout. $form"; return
  fi
  # P<TAB><path>: a git -C path or cd target that must be inside this worktree; X<TAB><why>: refused.
  checks=$(commands | BR="$branch" awk "BEGIN { FS = sprintf(\"%c\", 31); br = ENVIRON[\"BR\"] } { $skip_prefix"'
    if (w == "cd" || w == "pushd") {
      t = "~"
      for (k = i + 1; k <= NF; k++) { if ($k == "-") { t = "-"; break }; if ($k !~ /^-/) { t = $k; break } }
      if (t == "-") print "X\tcd - before git commit/push"; else print "P\t" t
      next
    }
    for (k = 1; k <= NF; k++) {
      v = $k; sub(/.*\//, "", v)
      if (v ~ /^(sh|bash|zsh|dash)$/ && $(k + 1) ~ /^-[A-Za-z]*c[A-Za-z]*$/ && $(k + 2) ~ /(^|[;&|(`[:space:]])git[[:space:]]/) { print "X\tgit run through " v " -c"; next }
      if (v != "git") continue
      j = k + 1; if ($j == "-C") { print "P\t" $(j + 1); j += 2 }
      if ($j != "commit" && $j != "push") continue
      if (k != i) { print "X\tgit " $j " run through " $i; next }
      if ($j == "commit") next
      n = 0
      for (m = j + 1; m <= NF; m++) {
        t = $m
        if (t == "-o") { m++; continue }
        if (t ~ /^--push-option=/ || t ~ /^-[uqvn]+$/ || t ~ /^--(set-upstream|quiet|verbose|dry-run|no-verify|verify|progress|no-progress|porcelain)$/) continue
        if (t ~ /^-/) { print "X\tgit push option " t; next }
        a[++n] = t
      }
      if (n < 2) { print "X\tgit push without an explicit remote and refspec (it would follow push.default and the upstream, which may be the base branch)"; next }
      if (n > 2) { print "X\tgit push with more than one refspec"; next }
      r = a[2]
      if (r ~ /^[+:]/) { print "X\tgit push refspec " r " (force or delete)"; next }
      src = r; dst = r
      if (index(r, ":")) { src = substr(r, 1, index(r, ":") - 1); dst = substr(r, index(r, ":") + 1) }
      sub(/^refs\/heads\//, "", src); sub(/^refs\/heads\//, "", dst)
      if ((src != "HEAD" && src != br) || (dst != br && r != "HEAD")) { print "X\tgit push refspec " r " (not this worktree'"'"'s branch " br ")"; next }
      next
    }
  }')
  why=$(printf '%s\n' "$checks" | grep '^X' | cut -f 2- | head -n 1)
  [ -n "$why" ] && { echo "Blocked $why. $form"; return; }
  # A target the guard cannot resolve ($VAR or $(...) other than a leading $HOME, `...`, ~user)
  # counts as outside: it may name the main checkout at run time.
  outside=$(printf '%s\n' "$checks" | grep '^P' | cut -f 2- | while IFS= read -r p; do
    case "$p" in ('$HOME'* | '${HOME}'*) q=${p#\$HOME}; q=${q#\$\{HOME\}} ;; (*) q=$p ;; esac
    case "$q" in (*'$'* | *'`'* | '~'[!/]*) printf '%s\n' "$p"; break ;; esac
    in_own "$(orca_abspath "$p" "$cwd")" root || { printf '%s\n' "$p"; break; }
  done)
  [ -n "$outside" ] && echo "Blocked git commit/push with $outside: it is outside this worktree ($own). $form"
}

# The own checkout: top level of the session's cwd, physical.
own=$(orca_top "$(orca_abspath "$cwd" /)")

case "$tool" in
Bash)
  cmd=$(printf '%s' "$input" | jq -r '.tool_input.command // empty' | strip_heredocs | join_lines)
  # Every role: an orca orchestration call runs as the calling terminal, which Orca attests from
  # these variables; the Run, its wake, and the messages belong to that terminal. Nothing
  # legitimate removes (env -u/--unset, unset, env -i) or reassigns (VAR=..., export VAR=...,
  # env VAR=...) them in a command line that calls orca orchestration.
  attest='ORCA_(TERMINAL_HANDLE|PANE_KEY|AGENT_PANE|AGENT_LAUNCH(_TOKEN)?|TAB_ID)'
  if printf '%s' "$cmd" | grep -Eq "(^|[;&|(\`[:space:]/])orca[[:space:]]+orchestration([[:space:]]|\$)" \
    && printf '%s' "$cmd" | grep -Eq "(^|[;&|(\`[:space:]'\"])$attest=|(-u[[:space:]]*|--unset[=[:space:]]+)['\"]?$attest([^A-Za-z0-9_]|\$)|(^|[;&|(\`[:space:]])unset([[:space:]]+[^;&|[:space:]]+)*[[:space:]]+['\"]?$attest([^A-Za-z0-9_]|\$)|(^|[;&|(\`[:space:]/])env([[:space:]]+(-u[[:space:]]*[^;&|[:space:]]+|--unset[=[:space:]][^;&|[:space:]]+|-[^;&|[:space:]]+|[A-Za-z_][A-Za-z0-9_]*=[^;&|[:space:]]*))*[[:space:]]+(-[A-Za-z]*i[A-Za-z]*|--ignore-environment|-)([[:space:];&|)]|\$)"; then
    cdeny "Blocked orca orchestration with the Orca attestation variables removed or reassigned ($attest, env -i). Every orca orchestration call runs as the calling terminal; run it from that terminal with the Orca environment unchanged."
  fi
  if [ "$role" = master ]; then
    git_sub 'worktree[[:space:]]+(add|remove|prune)' && deny "Use the orca CLI (orca worktree create / orca worktree rm) instead of raw git worktree commands."
    # orca worktree create: none in workflow mode direct; otherwise at most limits.maxWorktrees
    # task worktrees, failing closed when Orca cannot give the complete list of this
    # repository's worktrees.
    commands | awk "BEGIN { FS = sprintf(\"%c\", 31) } { $skip_prefix"'
      if (w == "orca" && $(i + 1) == "worktree" && $(i + 2) == "create") { found = 1; exit } }
      END { exit !found }' || exit 0
    orca_config_load "$own"
    [ "$(orca_config .workflow.mode)" = direct ] && deny "This repository's $ORCA_CONFIG_FILE sets workflow.mode \"direct\": implement in this main checkout and commit directly on the base ref. To use child worktrees, the user sets workflow.mode to \"worktree\"; do not edit it on your own.${ORCA_CONFIG_ERROR:+ Settings warning: $ORCA_CONFIG_ERROR}"
    max=$(orca_config .limits.maxWorktrees)
    main=$(orca_main_checkout "$own")
    n=$(cd "$own" 2>/dev/null && orca_cli worktree list --repo "path:${main:-$own}" --json 2>/dev/null \
      | jq -r 'select(.ok == true and (.result.worktrees | type) == "array" and .result.truncated != true)
        | [.result.worktrees[] | select(.isMainWorktree != true)] | length' 2>/dev/null)
    case "$n" in
    '' | *[!0-9]*) deny "Could not count this repository's task worktrees (orca worktree list failed or returned an incomplete list), so orca worktree create is blocked; the limit is $max (limits.maxWorktrees). Make sure Orca is running and retry.${ORCA_CONFIG_ERROR:+ Settings warning: $ORCA_CONFIG_ERROR}" ;;
    esac
    [ "$n" -ge "$max" ] && deny "This repository already has $n task worktree(s) and the limit is $max (limits.maxWorktrees). Integrate and remove one before creating another; do not raise the limit on your own.${ORCA_CONFIG_ERROR:+ Settings warning: $ORCA_CONFIG_ERROR}"
    exit 0
  fi
  # child, or unknown in scope.
  nocommit="Child worktree sessions do not commit, push, merge, or rebase. Leave the changes uncommitted and report; the master session reviews, commits, rebases, merges, and pushes."
  git_sub 'merge|rebase|cherry-pick|am|revert' && cdeny "$nocommit"
  if git_sub 'commit|push'; then
    # orca-dev-ops task worktrees (cc-*, cx-*) never commit. Another linked worktree (an Orca
    # bot's worker) commits and pushes its own branch, never the base branch.
    if [ "$role" = child ] && ! orca_task_worktree "$own"; then
      why=$(bot_vcs_reason)
      [ -n "$why" ] && deny "$why"
    else
      cdeny "$nocommit"
    fi
  fi

  # orca CLI: a worker talks to its coordinator and reads state; the master session creates
  # worktrees, terminals, runs, tasks, and dispatches.
  bad=$(orca_subs worktree | while IFS= read -r s; do
    case "$s" in (create | rm | remove | set) printf '%s\n' "$s"; break ;; esac
  done)
  [ -n "$bad" ] && cdeny "Only the master session creates, removes, or updates worktrees (orca worktree $bad)."
  bad=$(orca_subs terminal | while IFS= read -r s; do
    case "$s" in (create | close | send | split) printf '%s\n' "$s"; break ;; esac
  done)
  [ -n "$bad" ] && cdeny "Only the master session creates, closes, or sends input to terminals (orca terminal $bad). Talk to the coordinator with orca orchestration ask / send."
  bad=$(orca_subs orchestration | while IFS= read -r s; do
    case "$s" in
    ('' | -h | --help | ask | send | check | reply | dispatch-show | worker-show | run-current | task-list | inbox | request-show) ;;
    (*) printf '%s\n' "$s"; break ;;
    esac
  done)
  [ -n "$bad" ] && cdeny "A worker uses only orca orchestration ask, send, check, reply, dispatch-show, worker-show, run-current, task-list, inbox, and request-show; orca orchestration $bad belongs to the master session."
  printf '%s' "$cmd" | grep -Eq "(^|[;&|(\`[:space:]/'\"])orca-task-create\.sh['\"]?[[:space:]]+['\"]?-" \
    && cdeny "Blocked orca-task-create.sh (task-create is master-only). A worker talks to the coordinator with orca orchestration ask / send / check from this terminal."

  # heavy.commands (.orca-dev-ops.json of the main checkout): a listed heavy command runs only
  # through scripts/orca-heavy.sh run, which shares a few slots among all worktrees.
  orca_config_load "$own"
  heavy=$(HEAVY=$(orca_config '.heavy.commands // [] | .[]') heavy_hit)
  if [ -n "$heavy" ]; then
    wrapper="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)/scripts/orca-heavy.sh"
    cdeny "\"$heavy\" is a heavy command in this repository (heavy.commands in $ORCA_CONFIG_FILE). Run it through the shared slots so parallel worktrees do not overload the machine: sh \"$wrapper\" run -- <the same command>. It waits for a free slot and prints why while it waits."
  fi

  # Destructive and external operations. String matching is best effort, not a sandbox:
  # it catches the usual spellings of these commands, not every way to run them.
  ask='Ask the master session if this is really needed.'
  git_sub 'reset[[:space:]]+([^;&|]*[[:space:]])?--hard' && cdeny "Blocked git reset --hard in a child worktree. $ask"
  git_sub 'clean[[:space:]]+([^;&|]*[[:space:]])?(-[[:alpha:]]*f[[:alpha:]]*|--force)' && cdeny "Blocked git clean -f in a child worktree. $ask"
  git_sub 'branch[[:space:]]+([^;&|]*[[:space:]])?(-[[:alpha:]]*[dD][[:alpha:]]*|--delete)' && cdeny "Blocked git branch deletion in a child worktree. $ask"
  git_sub 'stash[[:space:]]+(drop|clear)' && cdeny "Blocked git stash drop/clear; the stash is shared by every worktree. $ask"
  git_sub 'update-ref' && cdeny "Blocked git update-ref in a child worktree. $ask"

  # git -C <path>: a path outside the own worktree is allowed only for read-only subcommands.
  outside=$(git_c | while IFS="$(printf '\t')" read -r sub p; do
    case "$sub" in (status | diff | log | show | rev-parse | ls-files | blame | grep) continue ;; esac
    in_own "$(orca_abspath "$p" "$cwd")" root || { printf '%s\n' "$p"; break; }
  done)
  [ -n "$outside" ] && cdeny "Blocked git -C $outside: it is outside this worktree ($own) and the subcommand is not read-only. $ask"

  # rm -r/-f: relative targets without .. are fine; absolute, ~, $HOME, or .. targets must resolve inside the own worktree.
  outside=$(rm_targets | while IFS= read -r t; do
    case "$t" in
    ('~'[!/]*) printf '%s\n' "$t"; break ;;
    (/* | '~'* | '$HOME'* | '${HOME}'* | *..*) ;;
    (*) continue ;;
    esac
    in_own "$(orca_abspath "$t" "$cwd")" || { printf '%s\n' "$t"; break; }
  done)
  [ -n "$outside" ] && cdeny "Blocked rm -r/-f on $outside: it is not inside this worktree ($own). $ask"

  cmd_has '(npm|pnpm|yarn)[[:space:]]+publish' && cdeny "Blocked package publish. $ask"
  cmd_has 'gh[[:space:]]+pr[[:space:]]+merge' && cdeny "Blocked gh pr merge; the master session merges. $ask"
  cmd_has 'gh[[:space:]]+repo[[:space:]]+delete' && cdeny "Blocked gh repo delete. $ask"
  cmd_has 'gh[[:space:]]+release[[:space:]]+(create|delete|upload|edit)' && cdeny "Blocked gh release changes. $ask"
  cmd_has 'supabase[[:space:]]+db[[:space:]]+(reset|push)' && cdeny "Blocked supabase db reset/push. $ask"
  cmd_has 'wrangler[[:space:]]+(deploy|delete)' && cdeny "Blocked wrangler deploy/delete. $ask"
  cmd_has 'firebase[[:space:]]+deploy' && cdeny "Blocked firebase deploy. $ask"
  ;;
Edit|Write|NotebookEdit)
  f=$(printf '%s' "$input" | jq -r '.tool_input.file_path // .tool_input.notebook_path // empty')
  [ -z "$f" ] && exit 0
  [ "$role" = unknown ] && deny "$unknown"
  f=$(orca_abspath "$f" "$cwd")
  ftop=$(orca_top "$f")
  # Outside any checkout (scratch dirs, /tmp): allowed.
  [ -z "$ftop" ] && exit 0
  # Checkouts of the session's own repository: the main checkout first, then linked worktrees.
  same=$(orca_worktrees "$own" | grep -Fx -- "$ftop")
  if [ "$role" = child ]; then
    # The settings are read from the main checkout only; a child never edits its copy either.
    [ "$f" = "$own/$ORCA_CONFIG_FILE" ] && deny "A child worktree session does not edit $ORCA_CONFIG_FILE; the repository settings belong to the user and the master session."
    [ "$ftop" = "$own" ] && exit 0
    if [ -n "$same" ] || orca_scoped "$ftop"; then
      deny "A child worktree session edits only its own worktree ($own), not $ftop."
    fi
    exit 0
  fi
  # master
  if [ "$ftop" != "$own" ]; then
    [ -n "$same" ] && deny "The master session does not edit linked worktrees ($ftop). Send instructions to the child through orca orchestration."
    orca_scoped "$ftop" || exit 0
    [ "$(orca_git_kind "$ftop")" = master ] || deny "The master session does not edit linked worktrees ($ftop)."
  fi
  repo=$ftop
  rel=${f#"$repo"/}
  # Documentation: any tool, any size.
  case "$rel" in .claude/*|references/*|docs/*|*.md) exit 0 ;; esac
  orca_config_load "$repo"
  # workflow.mode "direct": the master implements in its own main checkout, any tool, any size.
  # Another repository's main checkout keeps the limits below.
  [ "$ftop" = "$own" ] && [ "$(orca_config .workflow.mode)" = direct ] && exit 0
  maxf=$(orca_config .limits.smallChangeFiles) maxl=$(orca_config .limits.smallChangeLines)
  [ "$maxf" = 1 ] && files=file || files=files
  [ "$maxl" = 1 ] && lines=line || lines=lines
  limit="Implementation happens in a child worktree (orca worktree create). This main checkout allows documentation (*.md, docs/, references/, .claude/) at any size; other files Edit only, at most $maxf $files and $maxl changed $lines uncommitted in total (limits.smallChangeFiles, limits.smallChangeLines). Documentation-only commits go directly on the base branch and push; a commit with any non-documentation file goes on a task branch, never directly on the base branch.${ORCA_CONFIG_ERROR:+ Settings warning: $ORCA_CONFIG_ERROR}"
  case "$tool" in Edit) ;; *) deny "$limit" ;; esac
  # Lines this edit changes; empty when the edit uses replace_all.
  n=$(printf '%s' "$input" | jq '.tool_input | select(.replace_all != true) | [.old_string, .new_string] | map(. // "" | split("\n") | length) | max')
  [ -z "$n" ] && deny "$limit"
  # Existing uncommitted changes (tracked and untracked) as "added<TAB>deleted<TAB>path"; skipped when git fails.
  if existing=$(git -C "$repo" diff HEAD --numstat 2>/dev/null); then
    untracked=$(git -C "$repo" ls-files --others --exclude-standard 2>/dev/null | while IFS= read -r u; do
      [ -f "$repo/$u" ] && printf '%s\t0\t%s\n' "$(wc -l < "$repo/$u" | tr -d ' ')" "$u"
    done)
  else
    existing= untracked=
  fi
  # Non-doc files: per-file max(added, deleted), binary ("-") is over the limit.
  fits=$(printf '%s\n%s\n%s\t0\t%s\n' "$existing" "$untracked" "$n" "$rel" | awk -F '\t' -v maxf="$maxf" -v maxl="$maxl" '
    NF < 3 || $3 ~ /^(\.claude|references|docs)\// || $3 ~ /\.md$/ { next }
    { c = ($1 == "-" || $2 == "-") ? maxl + 1 : ($1 + 0 > $2 + 0 ? $1 + 0 : $2 + 0)
      if (!($3 in seen)) { seen[$3] = 1; files++ }
      total += c }
    END { print (files <= maxf + 0 && total <= maxl + 0) ? "yes" : "no" }')
  [ "$fits" = yes ] && exit 0
  deny "$limit"
  ;;
esac
exit 0
