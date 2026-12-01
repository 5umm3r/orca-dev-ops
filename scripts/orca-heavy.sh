#!/bin/sh
# Usage: orca-heavy.sh run [--] <command> [<arg>...]
#        orca-heavy.sh status
# Limits how many heavy commands (test suites, builds) the worktrees of one repository run at
# once on this machine, so parallel children do not slow the Mac down.
#   run     Waits for a free slot and for the machine to be calm enough, then runs <command> at
#           the configured priority, holds the slot while it runs, and exits with its exit code.
#   status  Prints the slots, the machine figures, the holders, and the waiters as JSON.
# Slots are directories <git common dir>/orca-heavy/slot-<n>, taken with mkdir (atomic); every
# worktree of the repository shares them. A slot whose holder process is gone is freed. A
# waiting command records itself in <git common dir>/orca-heavy/waiting/<pid>.json (worktree,
# command, reason), so status and the progress report can show it.
# Settings: built-in defaults, then the heavy section of the repository's .orca-dev-ops.json
# (read from the main checkout), then the per-machine file
# ${XDG_CONFIG_HOME:-~/.config}/orca-dev-ops/heavy.json (the same keys except commands):
#   concurrency      "auto" (default) or a number of slots. auto: max(1, min(cores / coresPerSlot,
#                    memory GB / memoryGBPerSlot)), rounded down.
#   coresPerSlot 6, memoryGBPerSlot 16
#   maxLoad 0.8      wait while the 1-minute load average exceeds cores * maxLoad
#   minFreeMemory 20 wait while the free memory is below this percentage
#   maxWaitSeconds 1800  after this long waiting in total, run anyway (with a warning): in a
#                    free slot when only the load or memory check held it back, else without one
#   priority "low"   normal, low (nice 10), or background (taskpolicy -b: efficiency cores only)
#   maxRunSeconds 3600  stop <command> (its whole process tree) after it has run this long; 0 off
#   idleSeconds 600  stop <command> when its process tree used less than idleCpuPercent of one
#                    core over the last idleSeconds (a hung run: no CPU, never exits); 0 off
#   idleCpuPercent 2 the CPU share (of one core) under which the tree counts as idle
# A stopped command gets TERM, then KILL after 10 s; the wrapper says why on stderr, frees the
# slot, and exits 124.
# While waiting it prints why on stderr, when the reason changes and once a minute.
# Without a git repository or a slot directory it can write to (a real mkdir is tried; a Codex
# child needs --add-dir for it), it warns and runs <command> directly.
# Exit codes: <command>'s own; 124 stopped (maxRunSeconds or idleSeconds); 64 usage error. Requires git and jq.
# Test hooks: ORCA_HEAVY_NCPU, ORCA_HEAVY_MEM_GB (machine figures), ORCA_HEAVY_PROBE (a command
# printing "<load1> <free memory percent>"), ORCA_HEAVY_POLL (seconds between checks, default 10),
# ORCA_HEAVY_WATCH_POLL (seconds between the watch's CPU checks, default 5).
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
. "$ROOT/hooks/orca-lib.sh"
usage() { printf 'orca-heavy: %s\nusage: orca-heavy.sh run [--] <command> [<arg>...] | status\n' "$*" >&2; exit 64; }
say() { printf 'orca-heavy: %s\n' "$*" >&2; }

cmd=${1:-}
case "$cmd" in
run) shift; [ "${1:-}" = -- ] && shift; [ $# -ge 1 ] || usage "run needs a command" ;;
status) shift; [ $# -eq 0 ] || usage "status takes no arguments" ;;
*) usage "unknown or missing command: $cmd" ;;
esac

# --- settings
defaults='{"concurrency":"auto","coresPerSlot":6,"memoryGBPerSlot":16,"maxLoad":0.8,"minFreeMemory":20,"maxWaitSeconds":1800,"priority":"low","maxRunSeconds":3600,"idleSeconds":600,"idleCpuPercent":2}'
settings=$defaults warning=
if git rev-parse --git-dir >/dev/null 2>&1; then
  orca_config_load "$PWD"
  [ "$ORCA_CONFIG_STATE" = invalid ] && warning=$ORCA_CONFIG_ERROR
  settings=$(printf '%s' "$ORCA_CONFIG" | jq -c --argjson d "$defaults" '$d * (.heavy // {} | del(.commands))')
fi
local_file=${XDG_CONFIG_HOME:-$HOME/.config}/orca-dev-ops/heavy.json
if [ -f "$local_file" ]; then
  why=$(jq -rs "$ORCA_CONFIG_DEFS"'
    if length != 1 or (.[0] | type) != "object" then "it must hold one JSON object"
    else .[0] | [((keys - ['"$ORCA_HEAVY_LOCAL_KEYS"'])[] | "unknown key \(.)"), '"$ORCA_HEAVY_CHECK"'] | join("; ") end' \
    "$local_file" 2>/dev/null) || why='it is not valid JSON'
  if [ -z "$why" ]; then
    settings=$(jq -c --argjson s "$settings" '$s * .' "$local_file")
  else
    warning="${warning:+$warning; }ignored $local_file ($why)"
  fi
fi
[ -z "$warning" ] || say "warning: $warning"
get() { printf '%s' "$settings" | jq -r ".$1"; }

# --- machine figures
ncpu=${ORCA_HEAVY_NCPU:-$(sysctl -n hw.ncpu 2>/dev/null || getconf _NPROCESSORS_ONLN 2>/dev/null || echo 1)}
if [ -n "${ORCA_HEAVY_MEM_GB:-}" ]; then memgb=$ORCA_HEAVY_MEM_GB
else
  bytes=$(sysctl -n hw.memsize 2>/dev/null) \
    || bytes=$(awk '/^MemTotal:/ { print $2 * 1024 }' /proc/meminfo 2>/dev/null)
  memgb=$(awk -v b="${bytes:-0}" 'BEGIN { printf "%d", b / 1073741824 }')
fi
conc=$(get concurrency)
if [ "$conc" = auto ]; then
  slots=$(awk -v c="$ncpu" -v m="$memgb" -v cs="$(get coresPerSlot)" -v ms="$(get memoryGBPerSlot)" \
    'BEGIN { a = int(c / cs); b = int(m / ms); s = (a < b) ? a : b; if (s < 1) s = 1; print s }')
else
  conc=$(awk -v c="$conc" 'BEGIN { printf "%d", c }')
  slots=$conc
fi
load_limit=$(awk -v c="$ncpu" -v f="$(get maxLoad)" 'BEGIN { printf "%.2f", c * f }')
min_free=$(get minFreeMemory)

# probe: prints "<load1> <free percent>"; "-" for a figure it cannot read.
probe() {
  if [ -n "${ORCA_HEAVY_PROBE:-}" ]; then sh -c "$ORCA_HEAVY_PROBE"; return; fi
  l=$(sysctl -n vm.loadavg 2>/dev/null | awk '{ print $2 }')
  [ -n "$l" ] || l=$(awk '{ print $1 }' /proc/loadavg 2>/dev/null)
  f=$(memory_pressure -Q 2>/dev/null | sed -n 's/.*free percentage: *\([0-9][0-9]*\)%.*/\1/p')
  [ -n "$f" ] || f=$(awk '/^MemTotal:/ { t = $2 } /^MemAvailable:/ { a = $2 } END { if (t) printf "%d", a * 100 / t }' /proc/meminfo 2>/dev/null)
  echo "${l:--} ${f:--}"
}
# busy <load> <free>: why the machine is too busy, or nothing.
busy() {
  awk -v l="$1" -v f="$2" -v ll="$load_limit" -v mf="$min_free" 'BEGIN {
    if (l != "-" && l + 0 > ll + 0) { printf "load %s > %s", l, ll; exit }
    if (f != "-" && f + 0 < mf + 0) printf "free memory %s%% < %s%%", f, mf }'
}

# --- slot directory: usable only when a real mkdir in it succeeds (a sandbox may deny writes
# that [ -w ] does not see).
lockdir=
if common=$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null); then
  lockdir=$common/orca-heavy
  { mkdir -p "$lockdir/waiting" && mkdir "$lockdir/.probe.$$" && rmdir "$lockdir/.probe.$$"; } 2>/dev/null || lockdir=
fi
alive() { perl -e 'exit((kill(0, $ARGV[0]) || $!{EPERM}) ? 0 : 1)' "$1" 2>/dev/null; }
mtime() { stat -f %m "$1" 2>/dev/null || stat -c %Y "$1" 2>/dev/null || date +%s; }
# reap: frees the slots whose holder is gone; a slot without an owner pid is kept for a minute
# (its owner file is being written). A slot is renamed before it is deleted, so a reap never
# deletes a slot that was freed and taken again in between. Dead waiters are dropped too.
reap() {
  now=$(date +%s)
  for d in "$lockdir"/slot-*; do
    [ -d "$d" ] || continue
    pid=$(jq -r '.pid // empty' "$d/owner" 2>/dev/null)
    if [ -n "$pid" ]; then alive "$pid" && continue
    else [ $((now - $(mtime "$d"))) -lt 60 ] && continue
    fi
    g=$lockdir/.reap.$$.${d##*/}
    mv "$d" "$g" 2>/dev/null && rm -rf "$g"
  done
  for f in "$lockdir"/waiting/*.json; do
    [ -f "$f" ] || continue
    pid=${f##*/}; pid=${pid%.json}
    alive "$pid" || rm -f "$f"
  done
}
holders() {
  for d in "$lockdir"/slot-*; do
    [ -f "$d/owner" ] && jq -c --arg s "${d##*/slot-}" '{slot: ($s | tonumber)} + .' "$d/owner" 2>/dev/null
  done | jq -sc 'sort_by(.slot)'
}
waiters() { cat "$lockdir"/waiting/*.json 2>/dev/null | jq -sc 'sort_by(.since)'; }

if [ "$cmd" = status ]; then
  set -- $(probe)
  h='[]' wl='[]'; [ -n "$lockdir" ] && { reap; h=$(holders); wl=$(waiters); }
  jq -n --argjson slots "$slots" --arg conc "$conc" --argjson ncpu "$ncpu" --argjson mem "$memgb" \
    --arg load "$1" --arg ll "$load_limit" --arg free "$2" --argjson mf "$min_free" \
    --argjson held "$h" --argjson wl "$wl" --arg dir "$lockdir" --arg w "$warning" --argjson s "$settings" '
    {slots: $slots, concurrency: (if $conc == "auto" then "auto" else ($conc | tonumber) end),
     cores: $ncpu, memoryGB: $mem, load: (if $load == "-" then null else ($load | tonumber) + 0 end),
     loadLimit: (($ll | tonumber) + 0), freeMemory: (if $free == "-" then null else ($free | tonumber) + 0 end),
     minFreeMemory: $mf, priority: $s.priority, maxWaitSeconds: $s.maxWaitSeconds,
     maxRunSeconds: $s.maxRunSeconds, idleSeconds: $s.idleSeconds, idleCpuPercent: $s.idleCpuPercent,
     held: $held, waiting: $wl, slotDir: (if $dir == "" then null else $dir end),
     warning: (if $w == "" then null else $w end)}'
  exit 0
fi

# --- run
runit() {
  case "$(get priority)" in
  low) nice -n 10 "$@" ;;
  background) if command -v taskpolicy >/dev/null 2>&1; then taskpolicy -b "$@"; else nice -n 19 "$@"; fi ;;
  *) "$@" ;;
  esac
}
nolock="no writable slot directory (not a git repository, or <git common dir>/orca-heavy is not writable from here; a Codex child needs --add-dir for it)"
# --- watch: runs <command> in the background and stops its process tree when it runs past
# maxRunSeconds or stays idle (under idleCpuPercent of one core) for idleSeconds.
max_run=$(get maxRunSeconds) idle_after=$(get idleSeconds) idle_pct=$(get idleCpuPercent)
watch_poll=${ORCA_HEAVY_WATCH_POLL:-5}
job=
# tree <pid>: <pid> and all its descendants, one per line.
tree() {
  ps -A -o pid= -o ppid= 2>/dev/null | awk -v r="$1" '
    { kid[$2] = kid[$2] " " $1 }
    END { q[1] = r; n = 1; for (i = 1; i <= n; i++) { print q[i]; m = split(kid[q[i]], k, " ")
          for (j = 1; j <= m; j++) q[++n] = k[j] } }'
}
# cpu_step <pid> <file>: CPU seconds <pid>'s tree used since the sample in <file> (a process
# new since then counts in full, so short-lived children such as a test runner's jobs count),
# then stores the new sample in <file>.
cpu_step() {
  ps -A -o pid= -o ppid= -o time= 2>/dev/null | awk -v r="$1" -v f="$2" '
    function sec(t,   d, n, a, s, i) { d = 0; if (index(t, "-")) { split(t, a, "-"); d = a[1]; t = a[2] }
      n = split(t, a, ":"); s = 0; for (i = 1; i <= n; i++) s = s * 60 + a[i]; return d * 86400 + s }
    BEGIN { while ((getline line < f) > 0) { split(line, a, " "); old[a[1]] = a[2] } close(f) }
    { kid[$2] = kid[$2] " " $1; t[$1] = sec($3) }
    END { q[1] = r; n = 1; for (i = 1; i <= n; i++) { m = split(kid[q[i]], k, " ")
          for (j = 1; j <= m; j++) q[++n] = k[j] }
          s = 0; printf "" > f
          for (i = 1; i <= n; i++) { p = q[i]; d = t[p] - ((p in old) ? old[p] : 0); if (d > 0) s += d
            print p, t[p] > f }
          printf "%.2f", s }'
}
# stop_tree <pid>: TERM to the tree, KILL to what is left after 10 s.
stop_tree() {
  pids=$(tree "$1")
  # shellcheck disable=SC2086
  kill -TERM $pids 2>/dev/null
  k=0; while alive "$1" && [ "$k" -lt 100 ]; do sleep 0.1; k=$((k + 1)); done
  for p in $pids; do alive "$p" && kill -KILL "$p" 2>/dev/null; done
}
# watched <command>: runit with the watch; exits with <command>'s code, or 124 when stopped.
watched() {
  if [ "$max_run" -eq 0 ] && [ "$idle_after" -eq 0 ]; then runit "$@"; return $?; fi
  exec 3<&0
  runit "$@" 0<&3 3<&- &
  job=$!
  exec 3<&-
  t0=$(date +%s) mark_t=$t0 used=0 why=
  sample=${TMPDIR:-/tmp}/orca-heavy-cpu.$$
  : > "$sample"
  ticks=$(awk -v p="$watch_poll" 'BEGIN { t = int(p / 0.2); print (t < 1) ? 1 : t }')
  while alive "$job" && [ -z "$why" ]; do
    # Short sleeps, so the end of <command> is seen at once.
    k=0; while [ "$k" -lt "$ticks" ] && alive "$job"; do sleep 0.2; k=$((k + 1)); done
    alive "$job" || break
    now=$(date +%s)
    if [ "$max_run" -gt 0 ] && [ $((now - t0)) -ge "$max_run" ]; then
      why="ran ${max_run}s (maxRunSeconds)"
    elif [ "$idle_after" -gt 0 ]; then
      # CPU used since the last busy mark; the mark moves on whenever that is at least
      # idleCpuPercent of the time since it.
      used=$(awk -v u="$used" -v s="$(cpu_step "$job" "$sample")" 'BEGIN { printf "%.2f", u + s }')
      if awk -v u="$used" -v d=$((now - mark_t)) -v p="$idle_pct" 'BEGIN { exit !(d > 0 && u * 100 >= d * p) }'; then
        mark_t=$now used=0
      elif [ $((now - mark_t)) -ge "$idle_after" ]; then
        why="used ${used} s of CPU in the last $((now - mark_t))s (under ${idle_pct}% of a core, idleSeconds $idle_after): hung?"
      fi
    fi
  done
  rm -f "$sample"
  if [ -n "$why" ]; then
    say "stopped: $why: $*"
    stop_tree "$job"
    wait "$job" 2>/dev/null
    job=
    return 124
  fi
  wait "$job"; c=$?
  job=
  return $c
}
if [ -z "$lockdir" ]; then
  say "warning: $nolock; running without a slot: $*"
  trap '[ -n "$job" ] && stop_tree "$job"; exit 130' INT
  trap '[ -n "$job" ] && stop_tree "$job"; exit 143' TERM
  watched "$@"
  exit $?
fi

poll=${ORCA_HEAVY_POLL:-10}
max_wait=$(get maxWaitSeconds)
start=$(date +%s) last_reason= last_say=0 held=
top=$(git rev-parse --show-toplevel 2>/dev/null) || top=$PWD
me=$lockdir/waiting/$$.json
# acquire: takes a free slot into $held. 0 taken, 1 all held, 2 the directory refuses writes.
acquire() {
  reap
  i=1
  while [ "$i" -le "$slots" ]; do
    d=$lockdir/slot-$i
    if mkdir "$d" 2>/dev/null; then
      t=$lockdir/.owner.$$
      jq -nc --argjson pid "$$" --arg wt "${top##*/}" --arg c "$cmdline" --argjson t "$(date +%s)" \
        '{pid: $pid, worktree: $wt, command: $c, since: $t}' > "$t" && mv "$t" "$d/owner"
      held=$d
      return 0
    fi
    [ -d "$d" ] || return 2
    i=$((i + 1))
  done
  return 1
}
# release: frees the held slot, only while its owner is still this process.
release() {
  rm -f "$me"
  [ -n "$held" ] && [ "$(jq -r '.pid // empty' "$held/owner" 2>/dev/null)" = "$$" ] && rm -rf "$held"
  held=
}
trap 'release' EXIT
trap '[ -n "$job" ] && stop_tree "$job"; release; exit 130' INT
trap '[ -n "$job" ] && stop_tree "$job"; release; exit 143' TERM
cmdline=$*
while :; do
  now=$(date +%s)
  waited=$((now - start))
  reason=$(busy $(probe))
  if [ -z "$reason" ]; then
    acquire; got=$?
    [ "$got" -eq 0 ] && break
    [ "$got" -eq 2 ] && { say "warning: $nolock; running without a slot: $cmdline"; break; }
    reason="all $slots slot(s) held: $(holders | jq -r 'map("\(.worktree) (\(.command))") | join(", ")')"
  fi
  if [ "$waited" -ge "$max_wait" ]; then
    # Out of patience: the load check is skipped, but a free slot is still taken so later
    # arrivals see this command.
    case "$reason" in
    "all "*) say "warning: waited ${waited}s (maxWaitSeconds $max_wait), running anyway without a slot: $reason" ;;
    *) if acquire; then say "warning: waited ${waited}s (maxWaitSeconds $max_wait), starting despite $reason"
       else say "warning: waited ${waited}s (maxWaitSeconds $max_wait), running anyway without a slot: $reason"; fi ;;
    esac
    break
  fi
  if [ "$reason" != "$last_reason" ] || [ $((now - last_say)) -ge 60 ]; then
    say "waiting (${waited}s): $reason"
    jq -nc --argjson pid "$$" --arg wt "${top##*/}" --arg c "$cmdline" --argjson t "$start" --arg r "$reason" \
      '{pid: $pid, worktree: $wt, command: $c, since: $t, reason: $r}' > "$me.tmp" 2>/dev/null && mv "$me.tmp" "$me"
    last_reason=$reason last_say=$now
  fi
  sleep "$poll"
done
rm -f "$me"
[ -n "$held" ] && say "slot ${held##*/slot-}/$slots ($conc: $ncpu cores, $memgb GB), priority $(get priority): $cmdline"
watched "$@"
code=$?
release
exit "$code"
