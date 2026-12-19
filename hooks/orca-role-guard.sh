#!/bin/sh
# PreToolUse guard: master plans, reviews, commits and pushes; child worktrees only implement.
# In workflow mode direct (.orca-dev-ops.json), the master also implements in its own main
# checkout without edit limits and creates no task worktrees; the child rules do not change.
# In workflow mode auto, the master's own main checkout has no edit limits while no task worktree
# exists (a turn over them is stopped once to ask for a Direct-Reason trailer) and the worktree-mode
# limits while one exists or Orca cannot list them.
# The master's small-change limits also cover file writes through Bash: a write it can see in
# the command is denied (PreToolUse), the rest is counted after the command (PostToolUse and
# PostToolUseFailure) and reported, and a turn that ends over the limits is stopped once (Stop).
# Misoperation prevention by string and path matching, not a sandbox. It applies to Claude
# sessions only; Codex is limited by its own sandbox flags and the AGENTS.md rules.
. "$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)/orca-lib.sh"
input=$(cat)
cwd=$(printf '%s' "$input" | jq -r '.cwd // empty')
tool=$(printf '%s' "$input" | jq -r '.tool_name // empty')
event=$(printf '%s' "$input" | jq -r '.hook_event_name // "PreToolUse"')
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
# strip_heredocs interp prints instead only the bodies of here-documents opened on a line that runs
# python, node, or ruby: the code the interpreter reads from them.
strip_heredocs() {
  awk -v want="${1:-}" 'BEGIN { q = ""; nd = 0; body = 0
      ire = "(^|[;&|(`[:space:]/])(python[0-9.]*|node|nodejs|ruby)([[:space:]]|$)" }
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
        if (want) { if (pr) print; next }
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
      if (!want) print
      if (nd && q == "") { body = 1; cur = 1; d = 0; bt = 0; pr = $0 ~ ire }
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
# newline is kept as \036, so a word never spans two output lines. `commands mark` prefixes a word
# that starts with a quote or a backslash with \035, so a quoted `>` is not a redirection.
commands() {
  printf '%s\n' "$cmd" | awk -v mark="${1:-}" 'BEGIN { US = sprintf("%c", 31); GS = sprintf("%c", 29); q = "" }
    function word() { if (inw) { out = out (n++ ? US : "") (mark && fq ? GS : "") w; w = ""; inw = 0 } }
    function flush() { word(); if (n) print out; out = ""; n = 0 }
    { for (i = 1; i <= length($0); i++) {
        c = substr($0, i, 1)
        if (q != "") {
          if (c == q) q = ""
          else if (c == "\\" && q == "\"" && i < length($0)) { i++; w = w substr($0, i, 1) }
          else w = w c
          continue
        }
        if (c == "\047" || c == "\"") { if (!inw) fq = 1; q = c; inw = 1; continue }
        if (c == "\\") { if (!inw) fq = 1; if (i < length($0)) { i++; w = w substr($0, i, 1) }; inw = 1; continue }
        if (c == " " || c == "\t") { word(); continue }
        if (index(";&|()`", c)) { flush(); continue }
        if (!inw) fq = 0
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
tab=$(printf '\t')
# --- The master's small-change limits (limits.smallChangeFiles, limits.smallChangeLines).
# own_limits: true when they may apply to this session's own checkout (the master in its main
# checkout, workflow.mode worktree or auto); sets wmode, maxf, maxl, and the limit message. In
# workflow.mode auto the caller lifts them with auto_free once it knows they would stop or report
# something.
own_limits() {
  [ "$role" = master ] || return 1
  orca_config_load "$own"
  wmode=$(orca_config .workflow.mode)
  [ "$wmode" = direct ] && return 1
  maxf=$(orca_config .limits.smallChangeFiles) maxl=$(orca_config .limits.smallChangeLines)
  set_limit
}
# task_worktree_count <checkout>: how many task worktrees (all but the main one) Orca lists for
# this repository; nothing when Orca cannot give the complete list.
task_worktree_count() {
  _twc_main=$(orca_main_checkout "$1")
  (cd "$1" 2>/dev/null && orca_cli worktree list --repo "path:${_twc_main:-$1}" --json 2>/dev/null) \
    | jq -r 'select(.ok == true and (.result.worktrees | type) == "array" and .result.truncated != true)
      | [.result.worktrees[] | select(.isMainWorktree != true)] | length' 2>/dev/null
}
# children_present <checkout>: true when a task worktree exists or the count cannot be known.
children_present() {
  _n=$(task_worktree_count "$1")
  case "$_n" in '' | *[!0-9]*) return 0 ;; esac
  [ "$_n" -ge 1 ]
}
# auto_free: true in workflow.mode auto while no task worktree of this repository exists; the
# master's own main checkout then has no edit limits (a turn over them asks for a reason at Stop).
auto_free() { [ "$wmode" = auto ] && ! children_present "$own"; }
# set_limit: the limit message for maxf and maxl.
set_limit() {
  [ "$maxf" = 1 ] && files=file || files=files
  [ "$maxl" = 1 ] && lines=line || lines=lines
  limit="Implementation happens in a child worktree (orca worktree create). This main checkout allows documentation (*.md, docs/, references/, .claude/) at any size; other files Edit only, at most $maxf $files and $maxl changed $lines uncommitted in total (limits.smallChangeFiles, limits.smallChangeLines). Documentation-only commits go directly on the base branch and push; a commit with any non-documentation file goes on a task branch, never directly on the base branch.${ORCA_CONFIG_ERROR:+ Settings warning: $ORCA_CONFIG_ERROR}"
}
# uncommitted_rows <repo>: its uncommitted changes as "added<TAB>deleted<TAB>path": tracked files
# against HEAD, and untracked files that are not ignored (their line count; "-" for a binary
# file). Nothing when git fails.
uncommitted_rows() {
  git -C "$1" diff HEAD --numstat 2>/dev/null || return 0
  _l=$(git -C "$1" ls-files --others --exclude-standard 2>/dev/null)
  [ -n "$_l" ] || return 0
  # grep -c '' counts lines (a last line without a newline too). With -I a binary file counts 0
  # or, with some greps (ugrep), is left out; either way it is binary when it is not empty.
  _c=$(cd "$1" 2>/dev/null && printf '%s\n' "$_l" | tr '\n' '\0' | xargs -0 grep -cIH '' /dev/null 2>/dev/null)
  { printf '%s\n' "$_c"; printf '\036\n'; printf '%s\n' "$_l"; } | awk '
    !sep && $0 == "\036" { sep = 1; next }
    !sep { i = length($0); while (i > 0 && substr($0, i, 1) != ":") i--; if (i > 1) n[substr($0, 1, i - 1)] = substr($0, i + 1) + 0; next }
    $0 != "" { print ((n[$0] > 0) ? n[$0] : "?") "\t" $0 }' \
    | while IFS="$tab" read -r c p; do
      if [ "$c" != "?" ]; then printf '%s\t0\t%s\n' "$c" "$p"
      elif [ -s "$1/$p" ]; then printf -- '-\t-\t%s\n' "$p"
      else printf '0\t0\t%s\n' "$p"; fi
    done
}
# nondoc_sum: reads uncommitted_rows lines and prints "count<TAB>path" per counted path, sorted:
# max(added, deleted) summed per path; binary counts as over the line limit. Not counted:
# documentation, and what orca-init writes (.codex/hooks/, .codex/hooks.json, .orca-dev-ops.json).
nondoc_sum() {
  awk -F '\t' -v over="$((maxl + 1))" 'NF < 3 || $3 ~ /^(\.claude|references|docs)\// || $3 ~ /\.md$/ { next }
    $3 ~ /^\.codex\/hooks\// || $3 == ".codex/hooks.json" || $3 == ".orca-dev-ops.json" { next }
    { c = ($1 == "-" || $2 == "-") ? over : ($1 + 0 > $2 + 0 ? $1 + 0 : $2 + 0); s[$3] += c }
    END { for (p in s) print s[p] "\t" p }' | sort -t "$tab" -k 2
}
# summ: "files lines" of nondoc_sum lines.
summ() { awk -F '\t' 'NF >= 2 { f++; t += $1 } END { print f + 0, t + 0 }'; }
# state_dir: where the guard keeps its per-call state, under the own checkout's git dir.
state_dir() {
  _g=$(git -C "$own" rev-parse --absolute-git-dir 2>/dev/null) && [ -n "$_g" ] \
    && mkdir -p "$_g/orca-guard" 2>/dev/null && printf '%s\n' "$_g/orca-guard"
}
# file_list: "path (N lines)" of nondoc_sum lines, comma-separated.
file_list() { awk -F '\t' 'NF >= 2 { printf "%s%s (%s line(s))", (n++ ? ", " : ""), $2, $1 }'; }

# --- Writes the master can see in a Bash command (PreToolUse).
# write_targets: what the simple commands in $cmd visibly write, one per line as
# "<kind><TAB><dir><TAB><path><TAB><extra>". <dir> is where the command runs: "." for the
# session's cwd, a cd target (tracked through the command line), or "?" when unknown.
#   W  <path> is written (> and >> redirections, tee, patch -o, patch's file argument)
#   E  <path> is edited in place if it is an existing file (sed -i, perl -i)
#   D  cp/mv/install to <path>; <extra> is the source (the target is <path>/<basename> for a directory)
#   A  git apply in <dir> of patch file <path> (relative to <extra>; "-" for standard input)
#   Q  patch in <dir> of patch file <path> (relative to <extra>; "-" for standard input)
#   X  <path> is python/node/ruby code given with -c/-e
write_targets() {
  # Arithmetic ((...)) and $((...)) compare with > and shift with >>; they write nothing.
  cmd=$(printf '%s' "$cmd" | sed -E 's/\(\([^()]*\)\)/ 0 /g')
  commands mark | awk 'BEGIN { FS = sprintf("%c", 31); GS = sprintf("%c", 29); base = "." }
    # compose(b, t): the directory t names when the shell is in b; "?" when it cannot be known.
    function compose(b, t,   u) {
      if (t ~ /`/ || t ~ /^~[^\/]/) return "?"
      u = t; sub(/^(\$HOME|\$\{HOME\})/, "", u)
      if (u ~ /\$/) return "?"
      if (t ~ /^(\/|~|\$)/) return t
      if (b == "?") return "?"
      return b == "." ? t : b "/" t
    }
    function emit(k, d, p, x) { gsub(/\t/, " ", p); gsub(/\t/, " ", x); print k "\t" d "\t" p "\t" (x == "" ? "." : x) }
    { for (k = 1; k <= NF; k++) { Q[k] = substr($k, 1, 1) == GS; if (Q[k]) $k = substr($k, 2) } }
    '"{ $skip_prefix"'
      if (i > NF || w == "[[") next
      split("", a); split("", c); n = 0; stdin = ""
      for (k = i + 1; k <= NF; k++) {
        t = $k
        if (!Q[k] && t ~ /^[0-9]*>>?$/) { if (k < NF) emit("W", base, $(k + 1)); k++; continue }
        if (!Q[k] && t ~ /^[0-9]*>>?[^>&]/) { sub(/^[0-9]*>>?/, "", t); emit("W", base, t); continue }
        if (!Q[k] && t == "<") { if (k < NF) stdin = $(k + 1); k++; continue }
        if (!Q[k] && t ~ /^<[^<(]/) { stdin = substr(t, 2); continue }
        a[++n] = t
      }
      if (w == "cd" || w == "pushd") {
        t = "~"; for (k = 1; k <= n; k++) if (a[k] !~ /^-./) { t = a[k]; break }
        base = (t == "-") ? "?" : compose(base, t); next
      }
      if (w == "sed" || w == "perl") {
        inpl = 0; m = 0
        for (k = 1; k <= n; k++) {
          t = a[k]
          if (t == "--in-place" || t ~ /^--in-place=/) { inpl = 1; continue }
          if (t == "-e" || t == "-f" || t == "--expression" || t == "--file" || (w == "perl" && t == "-E")) { k++; continue }
          if (w == "perl" && t ~ /^-[IMmx]/) continue
          if (t ~ /^-[A-Za-z]/) {
            ip = index(t, "i"); if (ip) inpl = 1
            # A cluster ending in the expression flag takes the next word, unless that letter is -i'"'"'s suffix.
            if (!ip && (t ~ /[ef]$/ || (w == "perl" && t ~ /E$/))) k++
            continue
          }
          if (t ~ /^-/) continue
          c[++m] = t
        }
        if (inpl) for (k = 1; k <= m; k++) emit("E", base, c[k])
        next
      }
      if (w == "tee") { for (k = 1; k <= n; k++) if (a[k] !~ /^-/) emit("W", base, a[k]); next }
      if (w == "cp" || w == "mv" || w == "install") {
        td = ""; m = 0; dirs = 0
        for (k = 1; k <= n; k++) {
          t = a[k]
          if (t == "-t" || t == "--target-directory") { td = a[++k]; continue }
          if (t ~ /^--target-directory=/) { td = substr(t, 20); continue }
          if (t ~ /^-t./) { td = substr(t, 3); continue }
          if ((w == "install" && t ~ /^-[mogS]$/) || t == "-S" || t == "--suffix") { k++; continue }
          if (w == "install" && t ~ /^-[A-Za-z]*d/) dirs = 1
          if (t ~ /^-/) continue
          c[++m] = t
        }
        if (dirs) next
        if (td != "") { for (k = 1; k <= m; k++) emit("D", base, td, c[k]); next }
        for (k = 1; k < m; k++) emit("D", base, c[m], c[k])
        next
      }
      if (w == "git") {
        j = 1; gd = base
        while (a[j] == "-C" && j < n) { gd = compose(gd, a[j + 1]); j += 2 }
        if (a[j] != "apply") next
        wr = 0; ro = 0; m = 0
        for (k = j + 1; k <= n; k++) {
          t = a[k]
          if (t == "--apply") { wr = 1; continue }
          if (t ~ /^--(check|stat|numstat|summary)$/) { ro = 1; continue }
          if (t == "-p" || t == "--directory" || t == "--exclude" || t == "--include") { k++; continue }
          if (t ~ /^-/) continue
          c[++m] = t
        }
        if (ro && !wr) next
        if (!m) emit("A", gd, (stdin == "" ? "-" : stdin), base)
        for (k = 1; k <= m; k++) emit("A", gd, c[k], gd)
        next
      }
      if (w == "patch") {
        pd = base; pf = ""; m = 0; dry = 0
        for (k = 1; k <= n; k++) {
          t = a[k]
          if (t == "--dry-run" || t == "-C" || t == "--check") { dry = 1; continue }
          if (t == "-d" || t == "--directory") { pd = compose(base, a[++k]); continue }
          if (t ~ /^--directory=/) { pd = compose(base, substr(t, 13)); continue }
          if (t ~ /^-d./) { pd = compose(base, substr(t, 3)); continue }
          if (t == "-i" || t == "--input") { pf = a[++k]; continue }
          if (t ~ /^--input=/) { pf = substr(t, 9); continue }
          if (t == "-o" || t == "--output") { emit("W", base, a[++k]); continue }
          if (t ~ /^-[prBzVFD]$/) { k++; continue }
          if (t ~ /^-/) continue
          c[++m] = t
        }
        if (dry) next
        if (m) { emit("W", pd, c[1]); next }
        if (pf != "") emit("Q", pd, pf, pd); else emit("Q", pd, (stdin == "" ? "-" : stdin), base)
        next
      }
      if (w ~ /^(python[0-9.]*|node|nodejs|ruby)$/) {
        for (k = 1; k < n; k++) {
          t = a[k]
          if (t == "-e" || t == "--eval" || t == "-p" || t == "--print" || (w ~ /^python/ && t ~ /^-[A-Za-z]*c$/)) { emit("X", base, a[k + 1]); break }
        }
        next
      }
    }'
}
# code_paths: the string-literal paths python/node/ruby code on stdin opens for writing:
# open('<path>', 'w'|'a'|'x'|'+'), writeFile/appendFile/createWriteStream('<path>'),
# Path('<path>').write_text/write_bytes, File.write('<path>'). A computed path is not seen.
code_paths() {
  grep -Eo "open\([[:space:]]*[rRbBfF]{0,2}['\"][^'\"]+['\"][[:space:]]*,[[:space:]]*(mode[[:space:]]*=[[:space:]]*)?['\"][a-z]*[wax+]|(writeFile|writeFileSync|appendFile|appendFileSync|createWriteStream)\([[:space:]]*['\"\`][^'\"\`]+['\"\`]|Path\([[:space:]]*[rR]?['\"][^'\"]+['\"][[:space:]]*\)\.write_(text|bytes)|File\.(write|binwrite)\([[:space:]]*['\"][^'\"]+['\"]" \
    | sed -E "s/^[^'\"\`]*['\"\`]([^'\"\`]+).*/\1/"
}
# bw_resolve <dir> <path>: the physical path <path> names from <dir> (as in write_targets);
# fails when it cannot be known ($VAR, $(...), ~user, an unknown directory).
bw_resolve() {
  [ "$1" = '?' ] && case "$2" in (/* | '~' | '~/'* | '$HOME'* | '${HOME}'*) set -- . "$2" ;; (*) return 1 ;; esac
  for _x in "$1" "$2"; do
    _q=${_x#\$HOME}; _q=${_q#\$\{HOME\}}
    case "$_q" in (*'$'* | *'`'* | '~'[!/]*) return 1 ;; esac
  done
  if [ "$1" = . ]; then _b=$cwd; else _b=$(orca_abspath "$1" "$cwd"); fi
  orca_abspath "$2" "$_b"
}
# own_nondoc <physical path>: prints the path relative to the own checkout when it is a
# non-documentation file there that git does not ignore (not under .git, and not what orca-init
# writes: .codex/hooks/, .codex/hooks.json, .orca-dev-ops.json).
own_nondoc() {
  [ "$1" != "$own" ] && [ "$(orca_top "$1")" = "$own" ] || return 1
  _r=${1#"$own"/}
  case "$_r" in (.git | .git/* | .claude/* | references/* | docs/* | *.md | .codex/hooks/* | .codex/hooks.json | .orca-dev-ops.json) return 1 ;; esac
  git -C "$own" check-ignore -q -- "$_r" 2>/dev/null && return 1
  printf '%s\n' "$_r"
}
# patch_paths <file>: the paths a unified diff changes (the ---/+++ header pairs, a/ and b/ dropped).
patch_paths() {
  awk '/^\+\+\+ / && prev ~ /^--- / { for (s = 1; s <= 2; s++) { p = substr(s == 1 ? prev : $0, 5); sub(/\t.*/, "", p)
      gsub(/^"|"$/, "", p); if (p == "/dev/null") continue; sub(/^[ab]\//, "", p); print p } }
    { prev = $0 }' "$1" 2>/dev/null
}
# bash_write_hit <raw command>: the first non-documentation file of the own checkout the command
# visibly writes, or a description of an unreadable patch it applies there; nothing otherwise.
bash_write_hit() {
  hit=$(write_targets | while IFS="$tab" read -r kind d p x; do
    case "$kind" in
    (W | E)
      abs=$(bw_resolve "$d" "$p") || continue
      [ "$kind" = E ] && [ ! -f "$abs" ] && continue
      own_nondoc "$abs" && break ;;
    (D)
      abs=$(bw_resolve "$d" "$p") || continue
      [ -d "$abs" ] && abs=$abs/${x##*/}
      own_nondoc "$abs" && break ;;
    (X)
      h=$(printf '%s\n' "$p" | tr '\036' '\n' | code_paths | while IFS= read -r l; do
        abs=$(bw_resolve "$d" "$l") || continue; own_nondoc "$abs" && break
      done)
      [ -n "$h" ] && { printf '%s\n' "$h"; break; } ;;
    (A | Q)
      gabs=$(bw_resolve "$d" .) || continue
      gtop=$(orca_top "$gabs"); [ "$gtop" = "$own" ] || continue
      pabs=
      [ "$p" = - ] || pabs=$(bw_resolve "$x" "$p") || pabs=
      if [ -z "$pabs" ]; then echo "the files of a patch the guard cannot read beforehand (standard input or a computed path)"; break; fi
      [ -f "$pabs" ] || continue
      # git apply takes paths from the top level; patch from its directory.
      [ "$kind" = A ] && pdir=$gtop || pdir=$gabs
      h=$(patch_paths "$pabs" | while IFS= read -r rel; do own_nondoc "$(orca_abspath "$rel" "$pdir")" && break; done)
      [ -n "$h" ] && { printf '%s\n' "$h"; break; } ;;
    esac
  done)
  [ -n "$hit" ] || hit=$(printf '%s\n' "$1" | strip_heredocs interp | code_paths | while IFS= read -r l; do
    abs=$(bw_resolve . "$l") || continue; own_nondoc "$abs" && break
  done)
  printf '%s' "$hit" | head -n 1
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

# id <field>: a field of the hook input, reduced to characters safe in a file name.
id() { printf '%s' "$input" | jq -r --arg f "$1" '.[$f] // empty' | tr -cd 'A-Za-z0-9_-'; }
case "$event" in
PreToolUse) ;;
PostToolUse | PostToolUseFailure)
  # The master's Bash command ran: count its non-documentation change against the snapshot that
  # PreToolUse took. Reported, never reverted; silent when nothing grew.
  [ "$tool" = Bash ] && own_limits || exit 0
  tid=$(id tool_use_id); [ -n "$tid" ] || exit 0
  dir=$(state_dir) || exit 0
  snap="$dir/bash-$tid"; [ -f "$snap" ] || exit 0
  after=$(uncommitted_rows "$own" | nondoc_sum)
  grown=$(printf '%s\n' "$after" | awk -F '\t' -v f="$snap" 'BEGIN { while ((getline l < f) > 0) if (split(l, x, "\t") >= 2) b[x[2]] = x[1] }
    NF >= 2 && (!($2 in b) || $1 + 0 > b[$2] + 0)')
  rm -f "$snap"
  [ -n "$grown" ] || exit 0
  set -- $(printf '%s\n' "$after" | summ)
  [ "$1" -gt "$maxf" ] || [ "$2" -gt "$maxl" ] || exit 0
  # workflow.mode auto with no task worktree: not reported; Stop asks for the reason once.
  auto_free && exit 0
  r="[orca-guard] This Bash command added non-documentation changes in the main checkout: $(printf '%s\n' "$grown" | file_list). Uncommitted non-documentation change now: $1 file(s) and $2 changed line(s); the limit is $maxf file(s) and $maxl line(s) (limits.smallChangeFiles, limits.smallChangeLines). Implementation belongs in a child worktree: move this change there. Set it aside with git stash (git stash push --include-untracked), or save it as a diff file outside this checkout, and hand it to the child; do not keep implementing here. The change was not reverted.${ORCA_CONFIG_ERROR:+ Settings warning: $ORCA_CONFIG_ERROR}"
  if [ "$event" = PostToolUse ]; then jq -n --arg r "$r" '{decision:"block",reason:$r}'
  else jq -n --arg r "$r" '{hookSpecificOutput:{hookEventName:"PostToolUseFailure",additionalContext:$r}}'; fi
  exit 0 ;;
Stop)
  # The master's turn ends with non-documentation change over the limits: stopped once per
  # session and state, so the coordinator decides what happens to it.
  own_limits || exit 0
  sid=$(id session_id); [ -n "$sid" ] || exit 0
  dir=$(state_dir) || exit 0
  after=$(uncommitted_rows "$own" | nondoc_sum)
  set -- $(printf '%s\n' "$after" | summ)
  [ "$1" -gt "$maxf" ] || [ "$2" -gt "$maxl" ] || exit 0
  fp=$(printf '%s\n' "$after" | cksum | tr -d ' \t')
  # The state record holds the reminder's kind too: in workflow.mode auto a task worktree created
  # or removed over the same change gets the other reminder.
  auto_free && kind=auto || kind=limits
  [ "$(cat "$dir/stop-$sid" 2>/dev/null)" = "$fp $kind" ] && exit 0
  printf '%s\n' "$fp $kind" > "$dir/stop-$sid" || exit 0
  find "$dir" -type f -name 'stop-*' -mtime +7 -exec rm -f {} + 2>/dev/null
  if [ "$kind" = auto ]; then
    r="[orca-guard] Workflow mode auto: the main checkout holds uncommitted non-documentation change beyond the small-change limits: $(printf '%s\n' "$after" | file_list). Total: $1 file(s) and $2 changed line(s); the limit is $maxf file(s) and $maxl line(s) (limits.smallChangeFiles, limits.smallChangeLines). No task worktree exists, so this is allowed. If you commit it directly, add the trailer \"Direct-Reason: <why this was implemented directly rather than in a child worktree or a subagent>\" to the commit message. If it has grown too large for the main checkout, move it to a child worktree instead (set it aside with git stash push --include-untracked, or as a diff file outside this checkout, and hand it to the child). If this session did not make the change, ask the user what to do with it. This reminder comes once for this state.${ORCA_CONFIG_ERROR:+ Settings warning: $ORCA_CONFIG_ERROR}"
    jq -n --arg r "$r" '{decision:"block",reason:$r}'
    exit 0
  fi
  r="[orca-guard] The main checkout still holds uncommitted non-documentation change beyond the small-change limits: $(printf '%s\n' "$after" | file_list). Total: $1 file(s) and $2 changed line(s); the limit is $maxf file(s) and $maxl line(s) (limits.smallChangeFiles, limits.smallChangeLines). Before ending the turn, choose one: move it to a child worktree (set it aside with git stash push --include-untracked, or as a diff file outside this checkout, and hand it to the child); set it aside and leave it for later; or ask the user what to do with it. If this session did not make the change (the user's own edits, or files a tool such as orca-init wrote), ask the user instead of setting it aside. This reminder comes once for this state.${ORCA_CONFIG_ERROR:+ Settings warning: $ORCA_CONFIG_ERROR}"
  jq -n --arg r "$r" '{decision:"block",reason:$r}'
  exit 0 ;;
*) exit 0 ;;
esac

case "$tool" in
Bash)
  raw=$(printf '%s' "$input" | jq -r '.tool_input.command // empty')
  cmd=$(printf '%s' "$raw" | strip_heredocs | join_lines)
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
    # The small-change limits: a write into a non-documentation file of this main checkout that
    # the command shows is denied; anything else is counted after it runs (PostToolUse), against
    # the snapshot taken at the end of this branch.
    lim=
    if own_limits; then
      lim=yes
      hit=$(bash_write_hit "$raw")
      [ -n "$hit" ] && ! auto_free && deny "Blocked: this command writes $hit in this main checkout through Bash. $limit For a small fix, use Edit within these limits; do not write files of this checkout through Bash."
    fi
    # snapshot: the non-documentation change before the command, for PostToolUse. Never fails the hook.
    snapshot() {
      [ -n "$lim" ] || return 0
      tid=$(id tool_use_id); [ -n "$tid" ] || return 0
      dir=$(state_dir) || return 0
      find "$dir" -type f -name 'bash-*' -mmin +120 -exec rm -f {} + 2>/dev/null
      uncommitted_rows "$own" | nondoc_sum > "$dir/bash-$tid" 2>/dev/null || rm -f "$dir/bash-$tid"
      return 0
    }
    # orca worktree create: none in workflow mode direct; otherwise at most limits.maxWorktrees
    # task worktrees, failing closed when Orca cannot give the complete list of this
    # repository's worktrees.
    commands | awk "BEGIN { FS = sprintf(\"%c\", 31) } { $skip_prefix"'
      if (w == "orca" && $(i + 1) == "worktree" && $(i + 2) == "create") { found = 1; exit } }
      END { exit !found }' || { snapshot; exit 0; }
    orca_config_load "$own"
    [ "$(orca_config .workflow.mode)" = direct ] && deny "This repository's $ORCA_CONFIG_FILE sets workflow.mode \"direct\": implement in this main checkout and commit directly on the base ref. To use child worktrees, the user sets workflow.mode to \"worktree\"; do not edit it on your own.${ORCA_CONFIG_ERROR:+ Settings warning: $ORCA_CONFIG_ERROR}"
    max=$(orca_config .limits.maxWorktrees)
    n=$(task_worktree_count "$own")
    case "$n" in
    '' | *[!0-9]*) deny "Could not count this repository's task worktrees (orca worktree list failed or returned an incomplete list), so orca worktree create is blocked; the limit is $max (limits.maxWorktrees). Make sure Orca is running and retry.${ORCA_CONFIG_ERROR:+ Settings warning: $ORCA_CONFIG_ERROR}" ;;
    esac
    [ "$n" -ge "$max" ] && deny "This repository already has $n task worktree(s) and the limit is $max (limits.maxWorktrees). Integrate and remove one before creating another; do not raise the limit on your own.${ORCA_CONFIG_ERROR:+ Settings warning: $ORCA_CONFIG_ERROR}"
    snapshot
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
  wmode=$(orca_config .workflow.mode)
  [ "$ftop" = "$own" ] && [ "$wmode" = direct ] && exit 0
  # workflow.mode "auto": the same, while no task worktree exists (checked only for an edit the
  # limits would deny).
  own_auto_free() { [ "$ftop" = "$own" ] && auto_free; }
  maxf=$(orca_config .limits.smallChangeFiles) maxl=$(orca_config .limits.smallChangeLines)
  set_limit
  case "$tool" in Edit) ;; *) own_auto_free && exit 0; deny "$limit" ;; esac
  # Lines this edit changes; empty when the edit uses replace_all.
  n=$(printf '%s' "$input" | jq '.tool_input | select(.replace_all != true) | [.old_string, .new_string] | map(. // "" | split("\n") | length) | max')
  [ -z "$n" ] && { own_auto_free && exit 0; deny "$limit"; }
  # Existing uncommitted non-documentation changes (tracked and untracked) plus this edit.
  set -- $({ uncommitted_rows "$repo"; printf '%s\t0\t%s\n' "$n" "$rel"; } | nondoc_sum | summ)
  [ "$1" -le "$maxf" ] && [ "$2" -le "$maxl" ] && fits=yes || fits=no
  [ "$fits" = yes ] && exit 0
  own_auto_free && exit 0
  deny "$limit"
  ;;
esac
exit 0
