#!/usr/bin/env bash
# Act on what Claude decided for this stage: labels, comments, commits, PRs, and the next dispatch.
# Claude only decides (structured output in $RESULT); this script does every write to GitHub.
source "$FOREMAN_HOME/scripts/lib.sh"

r() { jq -r "$1 // empty" <<<"${RESULT:-{\}}"; }

if [ "$STAGE" != finalize ] && [ -z "${RESULT:-}" ]; then
  needs_human "$NUMBER" "the $STAGE step finished without a result. See the [run]($RUN_URL)."
  exit 0
fi

author_of() { gh issue view "$1" -R "$REPO" --json author -q .author.login; }

# commit_and_push <message>: returns 1 when there was nothing to commit.
# A merge foreman started in prep (to pull in the base) counts as something to push.
commit_and_push() {
  git add -A
  if ! git diff --cached --quiet || [ -f "$(git rev-parse --git-dir)/MERGE_HEAD" ]; then
    git "${GIT_BOT[@]}" commit -q --no-edit -m "$1"
  fi
  if git rev-parse -q --verify "origin/$BRANCH" >/dev/null; then
    [ "$(git rev-parse HEAD)" = "$(git rev-parse "origin/$BRANCH")" ] && return 1
  fi
  git push -q origin "HEAD:$BRANCH"
}

# Conflict markers left in any file that conflicted?
markers_left() {
  local f
  for f in ${CONFLICTS:-}; do
    [ -f "$f" ] && grep -qE '^(<<<<<<<|>>>>>>>)( |$)' "$f" && echo "$f"
  done
  return 0
}

case "$STAGE" in
  triage)
    labels="$(labels_of "$NUMBER")"
    if ! printf '%s\n' "$labels" | grep -qE '^P[0-3]$'; then
      add_label "$NUMBER" "$(r .priority)"
      prio_line="Priority **$(r .priority)** (set by foreman): $(r .priority_reason)"
    else
      prio_line="Priority **$(printf '%s\n' "$labels" | grep -E '^P[0-3]$' | head -1)** (already set)"
    fi
    who="@$(author_of "$NUMBER")"
    if [ "$(r .code_change)" != "true" ]; then
      set_state "$NUMBER" foreman:not-code
      printf '%s\n\n%s\n\nThis doesn'"'"'t look like a code change (%s), so foreman will leave it to you.\nComment `/proceed` if you want it built anyway.' \
        "$prio_line" "$(r .summary)" "$(r .kind)" | comment "$NUMBER" triage
    elif [ "$(r .clear)" != "true" ]; then
      set_state "$NUMBER" needs-info
      { echo "$prio_line"; echo; echo "$who before this can be built well, foreman needs a bit more:"; echo
        jq -r '.questions[]? | "- " + .' <<<"$RESULT"; echo
        echo "Answer in a comment (or edit the issue) and foreman will look again. If you think it's clear enough as it is, comment \`/proceed\`."
      } | comment "$NUMBER" triage
    else
      { echo "$prio_line · $(r .kind) · size $(r .size)"; echo; r .summary; echo; echo "Clear enough to build. Planning next."; } \
        | comment "$NUMBER" triage
      dispatch plan "$NUMBER"
    fi ;;

  plan)
    size="$(r .size)"
    { echo "**Foreman plan**"; echo; r .plan_markdown; echo; echo "**Size:** $size"; } | comment "$NUMBER" plan
    if cfg_list '.plan_approval_sizes' | grep -qxF "$size"; then
      set_state "$NUMBER" foreman:awaiting-approval
      printf '@%s this is a size %s change, so foreman waits for you. Comment `/approve` (optionally with notes) to build it, or reply with changes to the plan.' \
        "$(author_of "$NUMBER")" "$size" | comment "$NUMBER" ack
    else
      set_state "$NUMBER" foreman:planned
      dispatch implement "$NUMBER"
    fi ;;

  implement)
    title="$(r .pr_title)"
    if ! commit_and_push "$title (#$NUMBER)"; then
      needs_human "$NUMBER" "the implementer made no changes. Its note: $(r .summary)"
      exit 0
    fi
    v="$(bash "$FOREMAN_HOME/scripts/verify.sh" "$BASE")"
    body="$RUNNER_TEMP/pr.md"
    { r .pr_body_markdown | sed '/^🤖 Generated with/d'
      r .pr_body_markdown | grep -qiE "(close[sd]?|fix(e[sd])?|resolve[sd]?) #$NUMBER\b" || { echo; echo "Closes #$NUMBER"; }
      echo; echo "---"; cat "$RUNNER_TEMP/verify.md"
      echo; echo "<sub>Opened by foreman. A separate reviewer runs next. Comment \`/fix <what>\` on this PR to send it back yourself.</sub>"
    } > "$body"
    pr_url="$(gh pr create -R "$REPO" --base "$BASE" --head "$BRANCH" --title "$title" --body-file "$body")"
    pr="${pr_url##*/}"
    set_state "$NUMBER" foreman:pr-open
    printf 'Opened %s. Review next.' "$pr_url" | comment "$NUMBER" ack
    dispatch review "$pr" 1 ;;

  review)
    max="$(cfg '.max_fix_rounds // 3')"
    verdict="$(r .verdict)"
    [ "${VERIFY:-none}" = failed ] && verdict=changes   # never approve red checks
    { echo "## Review, round $ROUND: $([ "$verdict" = approve ] && echo "approved ✅" || echo "changes needed")"; echo
      r .summary_markdown; echo
      if [ "$(jq '.must_fix | length' <<<"$RESULT")" -gt 0 ]; then
        echo "### Must fix"; jq -r '.must_fix[] | "- `\(.file)\(if .line then ":\(.line)" else "" end)` \(.problem)"' <<<"$RESULT"; echo; fi
      if [ "$(jq '(.suggestions // []) | length' <<<"$RESULT")" -gt 0 ]; then
        echo "### Suggestions (not blocking)"; jq -r '.suggestions[] | "- " + .' <<<"$RESULT"; echo; fi
      cat "$RUNNER_TEMP/verify.md"
    } | comment "$NUMBER" "review round=$ROUND verify=${VERIFY:-none}"
    if [ "$verdict" = approve ]; then
      set_state "$NUMBER" foreman:approved
      dispatch finalize "$NUMBER" "$ROUND"
    elif [ "$ROUND" -gt "$max" ]; then
      needs_human "$NUMBER" "still not passing review after $max fix rounds."
    else
      set_state "$NUMBER" foreman:changes-requested
      dispatch fix "$NUMBER" "$ROUND"
    fi ;;

  fix)
    left="$(markers_left)"
    if [ -n "$left" ]; then
      needs_human "$NUMBER" "foreman couldn't resolve the merge conflicts; markers are still in: $(echo $left). Nothing was pushed."
      exit 0
    fi
    msg="Address review (round $ROUND): $(r .summary | head -c 60)"
    [ "$NOTE" = "$CONFLICT_NOTE" ] && msg="Merge $BASE and resolve conflicts"
    if ! commit_and_push "$msg"; then
      needs_human "$NUMBER" "the fixer made no changes. Its note: $(r .summary)"
      exit 0
    fi
    printf 'Pushed fixes: %s' "$(r .summary)" | comment "$NUMBER" ack
    dispatch review "$NUMBER" $((ROUND + 1)) ;;

  finalize)
    pr="$NUMBER"
    has_label "$pr" foreman:approved || { echo "PR #$pr is not approved"; exit 0; }
    if [ "$(pr_mergeable "$pr")" = CONFLICTING ]; then
      printf 'Approved, but it conflicts with its base. Foreman will merge the base in and resolve the conflicts, then review again.' | comment "$pr" ack
      dispatch fix "$pr" 0 "$CONFLICT_NOTE"
      exit 0
    fi
    br="$(gh pr view "$pr" -R "$REPO" --json headRefName -q .headRefName)"; issue="${br#foreman/issue-}"
    last_review="$(latest_marked "$pr" review)"
    wants_auto=false
    { has_label "$issue" auto-merge || has_label "$pr" auto-merge; } && wants_auto=true
    allowed="$(cfg '.auto_merge_allowed // false')"
    if $wants_auto && [ "$allowed" = true ] && printf '%s' "$last_review" | grep -q 'verify=passed'; then
      gh pr merge "$pr" -R "$REPO" --squash --delete-branch
      set_state "$pr" foreman:merged; set_state "$issue" foreman:merged
      printf 'Merged #%s on its own, as the ticket asked.' "$pr" | comment "$issue" ack
      # A merge made with the Actions token fires no events, so check the other PRs here.
      sweep_conflicts "$pr"
    else
      why=""
      $wants_auto && [ "$allowed" != true ] && why=" (auto-merge was asked for, but this repo's config doesn't allow it)"
      $wants_auto && [ "$allowed" = true ] && why=" (auto-merge was asked for, but the checks didn't fully pass)"
      for u in $(cfg_list '.notify'); do gh pr edit "$pr" -R "$REPO" --add-reviewer "$u" >/dev/null 2>&1 || true; done
      printf '%s ready to merge%s. The reviewer approved it; the summary is above.' "$(mentions)" "$why" | comment "$pr" ready
    fi ;;
esac
