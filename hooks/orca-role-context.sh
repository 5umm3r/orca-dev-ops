#!/bin/sh
# SessionStart: tell the session which side of the Orca workflow it is on.
here="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
. "$here/orca-lib.sh"
cwd=$(jq -r '.cwd // empty')
base_ref="${CLAUDE_PLUGIN_ROOT:-$(dirname -- "$here")}/scripts/orca-base-ref.sh"
case "$(orca_role "$cwd")" in
master)
  orca_config_load "$cwd"
  mode=$(orca_config .launch.mode)
  if [ "$mode" = semi-auto ] || [ "$mode" = auto ]; then
    launch="$mode (agent $(orca_config .launch.agent), model $(orca_config .launch.model), effort $(orca_config .launch.effort); no Agent/Model/Effort questions"
    esc_model=$(orca_config .launch.escalate.model)
    if [ -n "$esc_model" ]; then
      launch="$launch; escalate: model $esc_model, effort $(orca_config .launch.escalate.effort)"
      top_model=$(orca_config .launch.top.model)
      # With top, the note follows both higher tiers, so it names them together ("each").
      each=
      [ -n "$top_model" ] && launch="$launch; top: model $top_model, effort $(orca_config .launch.top.effort)" each='; each'
      if [ "$mode" = auto ]; then
        launch="$launch${each:-,} chosen by the coordinator per the escalation criteria, no question"
      else
        launch="$launch${each:-,} only after a Model question"
      fi
    fi
    launch="$launch)"
  else
    launch='ask (Agent/Model/Effort questions before every launch)'
  fi
  base="- The base ref is what \`sh \"$base_ref\"\` prints; do not assume a branch name."
  wmode=$(orca_config .workflow.mode)
  if [ "$wmode" = auto ]; then
    work="- Workflow mode auto (workflow.mode in .orca-dev-ops.json): choose per task between implementing in this main checkout, subagents, and child task worktrees. This checkout has no edit limits while no task worktree exists; while one exists, the direct-edit limits apply (the PreToolUse guard enforces them). A direct commit of change over the limits carries a \`Direct-Reason:\` trailer. Direct work: after the repository's verification, commit on the base ref and push; child work is reviewed and integrated as usual.
$base"
  elif [ "$wmode" = direct ]; then
    work="- Workflow mode direct (workflow.mode in .orca-dev-ops.json): implement in this main checkout, with no edit limits; after the repository's verification, commit directly on the base ref and push. No child worktrees (\`orca worktree create\` is blocked); switching back is the user's edit of workflow.mode.
$base"
  else
    work="- Implementation runs in child task worktrees, not in this checkout.
$base
- The PreToolUse guard enforces the direct-edit limits of this checkout."
  fi
  ctx="[orca-workflow] This is the coordinator (master) session of a repository that uses the Orca worktree rules. Follow the \`orca-dev-ops\` skill.
$work
- Launch mode: $launch.${ORCA_CONFIG_ERROR:+ Settings warning: $ORCA_CONFIG_ERROR}" ;;
child)
  if ! orca_task_worktree "$(orca_top "$(orca_abspath "$cwd" /)")"; then
    ctx="[orca-workflow] This is a linked worktree of a repository that uses the Orca worktree rules, but not an orca-dev-ops task worktree (cc-*, cx-*), for example an Orca bot's worker. Follow the instructions of whoever dispatched you.
- You may commit on this worktree's own branch and push it explicitly: git push [-u] <remote> HEAD. Never push to, merge into, or rebase the base branch, and never force-push; the PreToolUse guard enforces this.
- The other worktree limits still apply: edits stay inside this worktree, and destructive or external commands are blocked."
    jq -n --arg ctx "$ctx" '{hookSpecificOutput:{hookEventName:"SessionStart",additionalContext:$ctx}}'
    exit 0
  fi
  ctx="[orca-workflow] This is a child (worker) session in an Orca task worktree. Implement the plan the coordinator sent and leave all changes uncommitted.
- Talk to the coordinator only through \`orca orchestration\`: \`ask\` for questions and \`send --type worker_done\` once to report, with the verification output and the rules confirmation in its body. Write the body to a file with the file-writing tool and send it with \`test -s <file> && ... --body-file <file>\`, so an empty body is never sent. Send no routine \`status\`: every message wakes the coordinator.
- Follow the repository's \"Orca worktree rules\"." ;;
unknown)
  ctx='[orca-workflow] The Orca role of this session (coordinator or worker) could not be determined; edits and mutating commands are blocked until it is (start Orca, or open the session in the right checkout).' ;;
*) exit 0 ;;
esac
jq -n --arg ctx "$ctx" '{hookSpecificOutput:{hookEventName:"SessionStart",additionalContext:$ctx}}'
