#!/usr/bin/env bash
# Get one stage ready: check the ticket is still live, check out the right branch,
# and build the prompt + Claude CLI args. Outputs: run_claude (true|false|skip), prompt, claude_args.
source "$FOREMAN_HOME/scripts/lib.sh"

skip() { echo "skip: $1"; echo "run_claude=skip" >> "$GITHUB_OUTPUT"; exit 0; }

state="$(gh issue view "$NUMBER" -R "$REPO" --json state -q .state)"
[ "$state" = "OPEN" ] || skip "#$NUMBER is $state"
has_label "$NUMBER" foreman:stopped && skip "#$NUMBER is stopped"

model() { cfg ".models.$1 // \"$2\""; }
READONLY="Read,Glob,Grep,Bash(gh issue view:*),Bash(gh issue list:*),Bash(gh pr view:*),Bash(gh pr diff:*),Bash(git log:*),Bash(git diff:*),Bash(git show:*),Bash(git status)"
NO_EDIT="Edit,Write,MultiEdit,NotebookEdit"

ctx="$RUNNER_TEMP/context.md"
: > "$ctx"
add() { printf '%s\n' "$@" >> "$ctx"; }

issue_block() {
  add "## The issue" ""
  render "$1" >> "$ctx"
  add ""
}

repo_notes() {
  local notes; notes="$(cfg '.notes // ""')"
  [ -n "$notes" ] && add "## Notes about this repo (from its foreman config)" "" "$notes" ""
  return 0
}

add "# Context" "" "Repository: $REPO" "Default branch: $DEFAULT_BRANCH"

case "$STAGE" in
  triage)
    set_state "$NUMBER" foreman:triaging
    issue_block "$NUMBER"
    tools="$READONLY"; deny="$NO_EDIT"; m="$(model triage claude-sonnet-5-5)"; turns=40 ;;

  plan)
    set_state "$NUMBER" foreman:planning
    issue_block "$NUMBER"; repo_notes
    add "Base branch for this work: $(base_branch_for "$NUMBER")"
    [ -n "$NOTE" ] && add "" "Note from the author: $NOTE"
    tools="$READONLY"; deny="$NO_EDIT"; m="$(model plan claude-opus-5-5)"; turns=80 ;;

  implement)
    base="$(base_branch_for "$NUMBER")"; br="$(issue_branch "$NUMBER")"
    if git ls-remote --exit-code --heads origin "$br" >/dev/null; then
      needs_human "$NUMBER" "branch \`$br\` already exists. Close its PR and delete the branch, then comment \`/approve\` to rebuild."
      skip "branch exists"
    fi
    plan="$(latest_marked "$NUMBER" plan)"
    [ -n "$plan" ] || { needs_human "$NUMBER" "no plan found to implement."; skip "no plan"; }
    git checkout -q -B "$br" "origin/$base"
    echo "BASE=$base" >> "$GITHUB_ENV"; echo "BRANCH=$br" >> "$GITHUB_ENV"
    set_state "$NUMBER" foreman:building
    issue_block "$NUMBER"; repo_notes
    add "## The plan to implement" "" "$plan" "" "You are on branch \`$br\`, cut from \`origin/$base\`."
    [ -n "$NOTE" ] && add "" "Note from the author when approving: $NOTE"
    tools="Read,Glob,Grep,Edit,Write,MultiEdit,Bash(git diff:*),Bash(git status),Bash(git log:*),$(allowed_commands)"
    deny="Bash(git push:*),Bash(git commit:*),Bash(gh pr create:*),Bash(gh pr merge:*)"
    m="$(model implement claude-opus-5-5)"; turns=250 ;;

  review|fix)
    pr_json="$(gh pr view "$NUMBER" -R "$REPO" --json headRefName,baseRefName,isDraft)"
    br="$(jq -r .headRefName <<<"$pr_json")"; base="$(jq -r .baseRefName <<<"$pr_json")"
    issue="${br#foreman/issue-}"
    [ "$issue" != "$br" ] || skip "PR #$NUMBER is not a foreman branch"
    git checkout -q -B "$br" "origin/$br"
    echo "BASE=$base" >> "$GITHUB_ENV"; echo "BRANCH=$br" >> "$GITHUB_ENV"; echo "ISSUE=$issue" >> "$GITHUB_ENV"
    issue_block "$issue"; repo_notes
    add "## Pull request #$NUMBER (branch \`$br\` → \`$base\`)" ""
    render "$NUMBER" >> "$ctx"
    add "" "Changed files:" "$(git diff --stat "origin/$base...HEAD")" ""

    if [ "$STAGE" = review ]; then
      set_state "$NUMBER" foreman:in-review
      v="$(bash "$FOREMAN_HOME/scripts/verify.sh" "$base")"
      echo "VERIFY=$v" >> "$GITHUB_ENV"
      add "## Checks foreman just ran on this branch (result: $v)" "" "$(cat "$RUNNER_TEMP/verify.md")" ""
      add "This is review round $ROUND. After round $(cfg '.max_fix_rounds // 3') a person takes over."
      # Edits are allowed so the reviewer can break code on purpose to see whether a test catches it.
      # The review stage never commits or pushes, so they are thrown away with the runner.
      tools="$READONLY,Edit,Write,$(allowed_commands)"; deny="NotebookEdit,Bash(git push:*),Bash(git commit:*)"; m="$(model review claude-opus-5-5)"; turns=120
    else
      set_state "$NUMBER" foreman:building
      review="$(latest_marked "$NUMBER" review)"
      add "## What to fix" ""
      [ -n "$review" ] && add "Latest review:" "" "$review" ""
      [ -n "$NOTE" ] && add "Instructions from a person (these take priority): $NOTE" ""
      tools="Read,Glob,Grep,Edit,Write,MultiEdit,Bash(git diff:*),Bash(git status),Bash(git log:*),$(allowed_commands)"
      deny="Bash(git push:*),Bash(git commit:*),Bash(gh pr merge:*)"
      m="$(model implement claude-opus-5-5)"; turns=200
    fi ;;

  finalize)
    echo "run_claude=false" >> "$GITHUB_OUTPUT"; exit 0 ;;

  *) echo "::error::unknown stage $STAGE"; exit 1 ;;
esac

tools="${tools%,}"
schema="$(jq -c . "$FOREMAN_HOME/schemas/$STAGE.json")"
{ cat "$FOREMAN_HOME/prompts/$STAGE.md"; echo; cat "$ctx"; } | set_output prompt
# allowed_bots turns off the action's default auto permission mode; turn it back on.
printf -- "--permission-mode auto --model %s --max-turns %s --allowedTools \"%s\" --disallowedTools \"%s\" --json-schema '%s'" \
  "$m" "$turns" "$tools" "$deny" "$schema" | set_output claude_args
echo "run_claude=true" >> "$GITHUB_OUTPUT"
