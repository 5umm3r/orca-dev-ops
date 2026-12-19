#!/bin/sh
# Tests for the settings loader in hooks/orca-lib.sh through scripts/orca-config.sh show.
. "$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)/helpers.sh"
script="$root/scripts/orca-config.sh"

repo="$tmp/dev/my repo"; mkdir -p "$repo"; new_repo "$repo"
child="$tmp/work trees/task one"; mkdir -p "$tmp/work trees"
git -C "$repo" worktree add -q -b task-one "$child" || exit 1
cfg="$repo/.orca-dev-ops.json"
defaults='{"workflow":{"mode":"worktree"},"launch":{"mode":"ask"},"limits":{"maxWorktrees":3,"smallChangeFiles":2,"smallChangeLines":20}}'

# show [<path>]: runs `orca-config.sh show`, stdout in $out (compact JSON), stderr in $err, exit code in $rc.
show() {
  sh "$script" show "$@" > "$tmp/out" 2> "$tmp/err"; rc=$?
  out=$(jq -c . "$tmp/out" 2>/dev/null) err=$(cat "$tmp/err")
}
has() { result "$1" yes "$(printf '%s' "$2" | grep -qF -- "$3" && echo yes || echo no)"; }
lacks() { result "$1" no "$(printf '%s' "$2" | grep -qF -- "$3" && echo yes || echo no)"; }

# --- missing file: defaults, exit 0
show "$repo"
result "missing: exit 0" 0 "$rc"
result "missing: defaults" "$defaults" "$out"
has "missing: stderr names the defaults" "$err" "built-in defaults"
(cd "$repo" && sh "$script" show > "$tmp/cwd-out" 2>/dev/null)
result "missing: default path is the cwd" "$defaults" "$(jq -c . "$tmp/cwd-out")"

# --- valid files: merged over the defaults
printf '{}\n' > "$cfg"; show "$repo"
result "empty object: exit 0" 0 "$rc"
result "empty object: defaults" "$defaults" "$out"
has "valid: stderr names the source" "$err" "source: $cfg"

printf '{"limits":{"maxWorktrees":5}}\n' > "$cfg"; show "$repo"
result "partial: exit 0" 0 "$rc"
result "partial: merged" '{"workflow":{"mode":"worktree"},"launch":{"mode":"ask"},"limits":{"maxWorktrees":5,"smallChangeFiles":2,"smallChangeLines":20}}' "$out"
lacks "partial: no warning" "$err" "warning"

full='{"workflow":{"mode":"direct"},"launch":{"mode":"auto","agent":"codex","model":"gpt-sol","effort":"xhigh"},"limits":{"maxWorktrees":1,"smallChangeFiles":0,"smallChangeLines":0}}'
printf '%s\n' "$full" > "$cfg"; show "$repo"
result "full: exit 0" 0 "$rc"
result "full: every key taken" "$full" "$out"

# --- workflow.mode: "worktree" (the default) or "direct"
printf '{"workflow":{"mode":"direct"}}\n' > "$cfg"; show "$repo"
result "workflow direct: exit 0" 0 "$rc"
result "workflow direct: taken" direct "$(printf '%s' "$out" | jq -r .workflow.mode)"
result "workflow direct: limits and launch keep their defaults" '{"mode":"ask"}|{"maxWorktrees":3,"smallChangeFiles":2,"smallChangeLines":20}' \
  "$(printf '%s' "$out" | jq -c .launch)|$(printf '%s' "$out" | jq -c .limits)"
printf '{"workflow":{"mode":"auto"}}\n' > "$cfg"; show "$repo"
result "workflow auto: exit 0" 0 "$rc"
result "workflow auto: taken" auto "$(printf '%s' "$out" | jq -r .workflow.mode)"
printf '{"workflow":{"mode":"worktree"}}\n' > "$cfg"; show "$repo"
result "workflow worktree: exit 0" 0 "$rc"
result "workflow worktree: same as the defaults" "$defaults" "$out"
printf '{"workflow":{}}\n' > "$cfg"; show "$repo"
result "empty workflow: exit 0" 0 "$rc"
result "empty workflow: mode worktree" worktree "$(printf '%s' "$out" | jq -r .workflow.mode)"
# launch and limits stay valid next to "direct" (kept for switching back).
printf '%s\n' '{"workflow":{"mode":"direct"},"launch":{"mode":"auto","agent":"claude","model":"claude-sonnet-5-5","effort":"medium"},"limits":{"maxWorktrees":1}}' > "$cfg"; show "$repo"
result "workflow direct with launch and limits: exit 0" 0 "$rc"
result "workflow direct with launch and limits: taken" 'direct|auto|1' "$(printf '%s' "$out" | jq -r '[.workflow.mode, .launch.mode, .limits.maxWorktrees] | map(tostring) | join("|")')"

# --- $schema: accepted as a non-empty string (for editors), never part of the effective settings
printf '%s\n' '{"$schema":"https://example.com/any.schema.json","workflow":{"mode":"direct"}}' > "$cfg"; show "$repo"
result "\$schema: exit 0" 0 "$rc"
result "\$schema: left out of the effective settings" '{"workflow":{"mode":"direct"},"launch":{"mode":"ask"},"limits":{"maxWorktrees":3,"smallChangeFiles":2,"smallChangeLines":20}}' "$out"
lacks "\$schema: not printed" "$(cat "$tmp/out")" 'schema'
lacks "\$schema: no warning" "$err" "warning"
printf '%s\n' '{"$schema":"not a URL, still a string"}' > "$cfg"; show "$repo"
result "\$schema any non-empty string: exit 0" 0 "$rc"
result "\$schema any non-empty string: defaults" "$defaults" "$out"

# --- deprecated monitor (ignored since 1.12.0): still valid, left out, with a warning
printf '{"limits":{"maxWorktrees":5},"monitor":{"wakeOnStatus":true,"timeoutMs":60000}}\n' > "$cfg"; show "$repo"
result "monitor: still valid, exit 0" 0 "$rc"
result "monitor: left out of the effective settings" '{"workflow":{"mode":"worktree"},"launch":{"mode":"ask"},"limits":{"maxWorktrees":5,"smallChangeFiles":2,"smallChangeLines":20}}' "$out"
has "monitor: deprecation warning on stderr" "$err" "orca-config: warning: monitor is ignored since 1.12.0; remove it from $cfg."
has "monitor: source still named" "$err" "source: $cfg"
printf '{"monitor":{}}\n' > "$cfg"; show "$repo"
result "empty monitor: exit 0" 0 "$rc"
has "empty monitor: deprecation warning" "$err" "monitor is ignored since 1.12.0"
# The loader's channel: ORCA_CONFIG_ERROR carries the notice while the state stays valid.
printf '{"monitor":{"wakeOnStatus":false}}\n' > "$cfg"
result "monitor: loader state and notice" "valid|monitor is ignored since 1.12.0; remove it from $cfg." \
  "$( . "$root/hooks/orca-lib.sh"; orca_config_load "$repo"; printf '%s|%s' "$ORCA_CONFIG_STATE" "$ORCA_CONFIG_ERROR")"
printf '{"limits":{"maxWorktrees":2}}\n' > "$cfg"
result "no monitor: no notice" "valid|" \
  "$( . "$root/hooks/orca-lib.sh"; orca_config_load "$repo"; printf '%s|%s' "$ORCA_CONFIG_STATE" "$ORCA_CONFIG_ERROR")"
printf '{"launch":{"agent":"claude","model":"claude-opus-5-5","effort":"high"}}\n' > "$cfg"; show "$repo"
result "ask with recommendations: exit 0" 0 "$rc"
result "ask with recommendations: mode stays ask" ask "$(printf '%s' "$out" | jq -r .launch.mode)"

esc='{"model":"claude-opus-5-5","effort":"high"}'
printf '{"launch":{"mode":"auto","agent":"claude","model":"claude-sonnet-5-5","effort":"medium","escalate":%s}}\n' "$esc" > "$cfg"; show "$repo"
result "escalate: exit 0" 0 "$rc"
result "escalate: taken" "$esc" "$(printf '%s' "$out" | jq -c .launch.escalate)"
result "escalate: mode stays auto" auto "$(printf '%s' "$out" | jq -r .launch.mode)"
printf '{"launch":{"mode":"auto","agent":"claude","model":"claude-sonnet-5-5","effort":"medium"}}\n' > "$cfg"; show "$repo"
result "escalate absent: exit 0" 0 "$rc"
result "escalate absent: no key" null "$(printf '%s' "$out" | jq -c .launch.escalate)"
printf '{"launch":{"mode":"semi-auto","agent":"claude","model":"claude-sonnet-5-5","effort":"medium"}}\n' > "$cfg"; show "$repo"
result "semi-auto: exit 0" 0 "$rc"
result "semi-auto: mode taken" semi-auto "$(printf '%s' "$out" | jq -r .launch.mode)"
printf '{"launch":{"mode":"semi-auto","agent":"claude","model":"claude-sonnet-5-5","effort":"medium","escalate":%s}}\n' "$esc" > "$cfg"; show "$repo"
result "semi-auto escalate: exit 0" 0 "$rc"
result "semi-auto escalate: taken" "$esc" "$(printf '%s' "$out" | jq -c .launch.escalate)"
top='{"model":"claude-fable-5-2","effort":"high"}'
printf '{"launch":{"mode":"auto","agent":"claude","model":"claude-sonnet-5-5","effort":"medium","escalate":%s,"top":%s}}\n' "$esc" "$top" > "$cfg"; show "$repo"
result "top with escalate: exit 0" 0 "$rc"
result "top with escalate: taken" "$top" "$(printf '%s' "$out" | jq -c .launch.top)"
printf '{"launch":{"mode":"semi-auto","agent":"claude","model":"claude-sonnet-5-5","effort":"medium","escalate":%s,"top":%s}}\n' "$esc" "$top" > "$cfg"; show "$repo"
result "semi-auto top with escalate: exit 0" 0 "$rc"
result "semi-auto top with escalate: taken" "$top" "$(printf '%s' "$out" | jq -c .launch.top)"

# --- read from the main checkout, never from the worktree
printf '{"limits":{"maxWorktrees":7}}\n' > "$cfg"
printf '{"limits":{"maxWorktrees":99}}\n' > "$child/.orca-dev-ops.json"
show "$child"
result "worktree: main checkout's file wins" 7 "$(printf '%s' "$out" | jq .limits.maxWorktrees)"
has "worktree: source is the main checkout" "$err" "source: $cfg"
rm -f "$cfg"; show "$child"
result "worktree: its own copy is ignored" "$defaults" "$out"
rm -f "$child/.orca-dev-ops.json"

# --- invalid files: ignored as a whole, defaults, exit 3, the reason on stderr
# invalid <name> <file content> <expected reason fragment>
invalid() {
  printf '%s' "$2" > "$cfg"; show "$repo"
  result "invalid $1: exit 3" 3 "$rc"
  result "invalid $1: defaults" "$defaults" "$out"
  has "invalid $1: reason" "$err" "$3"
}
invalid "bad JSON" '{"limits": ' "not valid JSON"
invalid "empty file" '' "exactly one JSON object"
invalid "two values" '{} {}' "exactly one JSON object"
invalid "array" '[]' "top level must be a JSON object"
invalid "unknown top-level key" '{"limits":{"maxWorktrees":9},"sandbox":{}}' "unknown key sandbox"
invalid "unknown nested key" '{"launch":{"mode":"ask","dangerouslySkipPermissions":true}}' "unknown key launch.dangerouslySkipPermissions"
invalid "section not an object" '{"monitor":true}' "monitor must be an object"
invalid "bad mode" '{"launch":{"mode":"yolo"}}' 'launch.mode must be "ask", "semi-auto", or "auto"'
invalid "bad agent" '{"launch":{"agent":"gemini"}}' 'launch.agent must be "claude" or "codex"'
invalid "empty model" '{"launch":{"model":""}}' "launch.model must be a non-empty string"
invalid "model with a space" '{"launch":{"model":"opus --dangerously-skip-permissions"}}' "launch.model must be a non-empty string"
invalid "numeric effort" '{"launch":{"effort":3}}' "launch.effort must be a non-empty string"
invalid "auto without effort" '{"launch":{"mode":"auto","agent":"claude","model":"claude-opus-5-5"}}' 'mode "auto" needs agent, model, and effort'
invalid "auto alone" '{"launch":{"mode":"auto"}}' 'mode "auto" needs agent, model, and effort'
invalid "semi-auto without effort" '{"launch":{"mode":"semi-auto","agent":"claude","model":"claude-opus-5-5"}}' 'launch.mode "semi-auto" needs agent, model, and effort'
invalid "semi-auto alone" '{"launch":{"mode":"semi-auto"}}' 'mode "semi-auto" needs agent, model, and effort'
invalid "profiles is an unknown launch key" '{"launch":{"profiles":{"max":{"model":"m","effort":"high"}}}}' "unknown key launch.profiles"
ea='"mode":"auto","agent":"claude","model":"claude-sonnet-5-5","effort":"medium"'
invalid "escalate with mode ask" '{"launch":{"mode":"ask","escalate":{"model":"m","effort":"high"}}}' 'launch.escalate is only valid with mode "semi-auto" or "auto"'
invalid "escalate without a mode" '{"launch":{"agent":"claude","model":"m","effort":"low","escalate":{"model":"m2","effort":"high"}}}' 'launch.escalate is only valid with mode "semi-auto" or "auto"'
invalid "escalate with an unknown key" '{"launch":{'"$ea"',"escalate":{"model":"m","effort":"high","agent":"codex"}}}' "launch.escalate.agent is not allowed"
invalid "escalate without effort" '{"launch":{'"$ea"',"escalate":{"model":"m"}}}' "launch.escalate.effort must be a non-empty string"
invalid "escalate without model" '{"launch":{'"$ea"',"escalate":{"effort":"high"}}}' "launch.escalate.model must be a non-empty string"
invalid "escalate with a numeric model" '{"launch":{'"$ea"',"escalate":{"model":5,"effort":"high"}}}' "launch.escalate.model must be a non-empty string"
invalid "escalate with an empty effort" '{"launch":{'"$ea"',"escalate":{"model":"m","effort":""}}}' "launch.escalate.effort must be a non-empty string"
invalid "escalate model with a space" '{"launch":{'"$ea"',"escalate":{"model":"opus --x","effort":"high"}}}' "launch.escalate.model must be a non-empty string"
invalid "escalate not an object" '{"launch":{'"$ea"',"escalate":"opus"}}' "launch.escalate must be an object"
invalid "escalate null" '{"launch":{'"$ea"',"escalate":null}}' "launch.escalate must be an object"
invalid "escalate outside launch" '{"escalate":{"model":"m","effort":"high"}}' "unknown key escalate"
ex='"escalate":{"model":"m","effort":"high"}'
invalid "top without escalate" '{"launch":{'"$ea"',"top":{"model":"f","effort":"high"}}}' "launch.top is only valid together with escalate"
invalid "top with mode ask" '{"launch":{"mode":"ask",'"$ex"',"top":{"model":"f","effort":"high"}}}' 'launch.escalate is only valid with mode "semi-auto" or "auto"'
invalid "top with mode ask, no escalate" '{"launch":{"mode":"ask","top":{"model":"f","effort":"high"}}}' "launch.top is only valid together with escalate"
invalid "top with an unknown key" '{"launch":{'"$ea"','"$ex"',"top":{"model":"f","effort":"high","agent":"codex"}}}' "launch.top.agent is not allowed"
invalid "top with an empty model" '{"launch":{'"$ea"','"$ex"',"top":{"model":"","effort":"high"}}}' "launch.top.model must be a non-empty string without spaces"
invalid "top without effort" '{"launch":{'"$ea"','"$ex"',"top":{"model":"f"}}}' "launch.top.effort must be a non-empty string without spaces"
invalid "top effort with a space" '{"launch":{'"$ea"','"$ex"',"top":{"model":"f","effort":"high --x"}}}' "launch.top.effort must be a non-empty string without spaces"
invalid "top not an object" '{"launch":{'"$ea"','"$ex"',"top":"fable"}}' "launch.top must be an object"
invalid "top outside launch" '{"top":{"model":"f","effort":"high"}}' "unknown key top"
invalid "maxWorktrees 0" '{"limits":{"maxWorktrees":0}}' "limits.maxWorktrees must be an integer >= 1"
invalid "maxWorktrees fraction" '{"limits":{"maxWorktrees":2.5}}' "limits.maxWorktrees must be an integer >= 1"
invalid "negative smallChangeFiles" '{"limits":{"smallChangeFiles":-1}}' "limits.smallChangeFiles must be an integer >= 0"
invalid "string smallChangeLines" '{"limits":{"smallChangeLines":"20"}}' "limits.smallChangeLines must be an integer >= 0"
invalid "wakeOnStatus string" '{"monitor":{"wakeOnStatus":"true"}}' "monitor.wakeOnStatus must be true or false"
invalid "timeoutMs 0" '{"monitor":{"timeoutMs":0}}' "monitor.timeoutMs must be an integer > 0"
invalid "several problems" '{"x":1,"limits":{"maxWorktrees":0}}' "unknown key x; limits.maxWorktrees"
invalid "bad workflow mode" '{"workflow":{"mode":"foo"}}' 'workflow.mode must be "worktree", "direct", or "auto"'
invalid "workflow mode with different case" '{"workflow":{"mode":"Direct"}}' 'workflow.mode must be "worktree", "direct", or "auto"'
invalid "workflow mode auto with different case" '{"workflow":{"mode":"Auto"}}' 'workflow.mode must be "worktree", "direct", or "auto"'
invalid "numeric workflow mode" '{"workflow":{"mode":1}}' 'workflow.mode must be "worktree", "direct", or "auto"'
invalid "null workflow mode" '{"workflow":{"mode":null}}' 'workflow.mode must be "worktree", "direct", or "auto"'
invalid "unknown key under workflow" '{"workflow":{"mode":"direct","commitTo":"main"}}' "unknown key workflow.commitTo"
invalid "workflow not an object" '{"workflow":"direct"}' "workflow must be an object"
invalid "mode outside workflow" '{"mode":"direct"}' "unknown key mode"
invalid "numeric \$schema" '{"$schema":1}' '$schema must be a non-empty string'
invalid "empty \$schema" '{"$schema":""}' '$schema must be a non-empty string'
invalid "null \$schema" '{"$schema":null}' '$schema must be a non-empty string'
invalid "object \$schema" '{"$schema":{"$ref":"x"}}' '$schema must be a non-empty string'
invalid "\$schema nested in a section" '{"workflow":{"$schema":"x"}}' 'unknown key workflow.$schema'
has "invalid: stderr says the defaults apply" "$err" "built-in defaults apply"
rm -f "$cfg"; mkdir "$cfg"; show "$repo"
result "invalid directory: exit 3" 3 "$rc"
has "invalid directory: reason" "$err" "not a readable regular file"
rmdir "$cfg"

# --- opt-in keys (ORCA_CONFIG_OPT_IN, used by orca-init.sh): a suggested value is offered only
# where adding it keeps the file valid
# with_suggestions <file content>: the content with every suggested value added, compact.
with_suggestions() {
  (. "$root/hooks/orca-lib.sh"; printf '%s' "$1" | jq -c --argjson d "$ORCA_CONFIG_DEFAULTS" \
    "def opt_in: $ORCA_CONFIG_OPT_IN;"' . as $f | reduce ($d * $f | opt_in | select(has("value"))) as $o ($f; setpath($o.path; $o.value))')
}
for base in '{}' '{"launch":{"mode":"ask","agent":"claude"}}' '{"launch":{'"$ea"'}}' \
    '{"launch":{"mode":"auto","agent":"codex","model":"gpt-sol","effort":"high"}}'; do
  with_suggestions "$base" > "$cfg"; show "$repo"
  result "opt-in suggestions on $base: still valid" 0 "$rc"
done
with_suggestions '{"launch":{'"$ea"'}}' > "$cfg"; show "$repo"
result "opt-in suggestion: escalate with auto and claude" '{"model":"claude-opus-5-5","effort":"high"}' "$(printf '%s' "$out" | jq -c .launch.escalate)"
with_suggestions '{"launch":{"mode":"semi-auto","agent":"claude","model":"claude-sonnet-5-5","effort":"medium"}}' > "$cfg"; show "$repo"
result "opt-in suggestion: semi-auto and claude still valid" 0 "$rc"
result "opt-in suggestion: escalate with semi-auto and claude" '{"model":"claude-opus-5-5","effort":"high"}' "$(printf '%s' "$out" | jq -c .launch.escalate)"
result "opt-in suggestion: none with semi-auto and codex" null "$(with_suggestions '{"launch":{"mode":"semi-auto","agent":"codex","model":"m","effort":"e"}}' | jq -c .launch.escalate)"
result "opt-in suggestion: none with ask" '{"launch":{"mode":"ask","agent":"claude"}}' "$(with_suggestions '{"launch":{"mode":"ask","agent":"claude"}}')"
result "opt-in suggestion: none with codex" null "$(with_suggestions '{"launch":{"mode":"auto","agent":"codex","model":"m","effort":"e"}}' | jq -c .launch.escalate)"
ee='"mode":"auto","agent":"claude","model":"claude-sonnet-5-5","effort":"medium","escalate":{"model":"claude-opus-5-5","effort":"high"}'
with_suggestions '{"launch":{'"$ee"'}}' > "$cfg"; show "$repo"
result "opt-in suggestion: top with escalate still valid" 0 "$rc"
result "opt-in suggestion: top with escalate, auto, and claude" '{"model":"claude-fable-5-2","effort":"high"}' "$(printf '%s' "$out" | jq -c .launch.top)"
with_suggestions '{"launch":{"mode":"semi-auto","agent":"claude","model":"claude-sonnet-5-5","effort":"medium","escalate":{"model":"claude-opus-5-5","effort":"high"}}}' > "$cfg"; show "$repo"
result "opt-in suggestion: top with escalate and semi-auto still valid" 0 "$rc"
result "opt-in suggestion: top with escalate and semi-auto" '{"model":"claude-fable-5-2","effort":"high"}' "$(printf '%s' "$out" | jq -c .launch.top)"
result "opt-in suggestion: no top without escalate" null "$(with_suggestions '{"launch":{'"$ea"'}}' | jq -c .launch.top)"
result "opt-in suggestion: no top with codex" null "$(with_suggestions '{"launch":{"mode":"auto","agent":"codex","model":"m","effort":"e","escalate":{"model":"m2","effort":"e2"}}}' | jq -c .launch.top)"
rm -f "$cfg"

# --- usage
usage() { sh "$script" "$@" >/dev/null 2>&1; echo "$?"; }
result "no command" 64 "$(usage)"
result "unknown command" 64 "$(usage set x)"
result "too many arguments" 64 "$(usage show "$repo" extra)"
result "not a repository" 65 "$(usage show "$tmp/scratch")"

# --- heavy (opt-in, no defaults): taken as written
printf '%s\n' '{"heavy":{"concurrency":2,"commands":["xcodebuild"]}}' > "$cfg"; show "$repo"
result "heavy: exit 0" 0 "$rc"
result "heavy: taken, no defaults added" '{"concurrency":2,"commands":["xcodebuild"]}' "$(printf '%s' "$out" | jq -c .heavy)"
printf '%s\n' '{"heavy":{"concurrency":"x","priority":"high","commands":[""],"y":1}}' > "$cfg"; show "$repo"
result "heavy invalid: exit 3" 3 "$rc"
has "heavy invalid: every problem" "$err" 'unknown key heavy.y; heavy.concurrency must be "auto" or an integer >= 1; heavy.priority must be "normal", "low", or "background"; heavy.commands must be an array of non-empty strings'
rm -f "$cfg"

exit "$fail"
