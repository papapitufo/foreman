# Shared helpers for foreman scripts. Sourced, not run.
set -euo pipefail

REPO="$GITHUB_REPOSITORY"
RUN_URL="${GITHUB_SERVER_URL}/${GITHUB_REPOSITORY}/actions/runs/${GITHUB_RUN_ID}"
DEFAULT_BRANCH="$(gh repo view "$REPO" --json defaultBranchRef -q .defaultBranchRef.name)"

# Every label foreman uses to mark where a ticket is. A ticket carries at most one.
STATE_LABELS="foreman:triaging foreman:planning needs-info foreman:not-code foreman:planned foreman:awaiting-approval foreman:building foreman:pr-open foreman:in-review foreman:changes-requested foreman:approved foreman:merged needs-human foreman:stopped"

cfg()      { yq "$1" "$FOREMAN_CONFIG"; }
cfg_list() { yq "($1 // []) | .[]" "$FOREMAN_CONFIG"; }

is_allowed() { cfg_list '.allowed_authors' | grep -qxF "$1"; }

mentions() { cfg_list '.notify' | sed 's/^/@/' | paste -sd' ' -; }

labels_of() { gh issue view "$1" -R "$REPO" --json labels -q '.labels[].name'; }
has_label() { labels_of "$1" | grep -qxF "$2"; }

# set_state <number> <label>: swap whatever state label the ticket has for <label>.
set_state() {
  local num="$1" new="$2" remove=()
  while IFS= read -r l; do
    [ -n "$l" ] || continue
    for s in $STATE_LABELS; do [ "$l" = "$s" ] && [ "$l" != "$new" ] && remove+=("$l"); done
  done < <(labels_of "$num")
  local args=(--add-label "$new")
  [ ${#remove[@]} -gt 0 ] && args+=(--remove-label "$(IFS=,; echo "${remove[*]}")")
  gh issue edit "$num" -R "$REPO" "${args[@]}" >/dev/null
}

add_label() { gh issue edit "$1" -R "$REPO" --add-label "$2" >/dev/null; }

# comment <number> <marker>  (body on stdin). The marker lets later stages find this comment.
comment() {
  local num="$1" marker="$2" body
  body="$(cat)"
  printf '<!-- foreman:%s -->\n%s\n\n<sub>foreman · %s · [run](%s)</sub>\n' \
    "$marker" "$body" "${STAGE:-route}" "$RUN_URL" | gh issue comment "$num" -R "$REPO" --body-file - >/dev/null
}

# latest_marked <number> <marker>: body of the newest foreman comment with that marker.
latest_marked() {
  gh api "repos/$REPO/issues/$1/comments" --paginate \
    -q "[.[] | select(.body | contains(\"<!-- foreman:$2\"))] | last | .body // \"\""
}

# dispatch <stage> <number> [round] [note]: start the next stage as its own run.
dispatch() {
  gh workflow run foreman.yml -R "$REPO" --ref "$DEFAULT_BRANCH" \
    -f stage="$1" -f number="$2" -f round="${3:-0}" -f note="${4:-}"
  echo "dispatched $1 #$2 (round ${3:-0})"
}

issue_branch() { echo "foreman/issue-$1"; }

# Which base branch an issue's PR targets: first branch_rules entry whose label the issue has.
base_branch_for() {
  local num="$1" labels rule_count i label
  labels="$(labels_of "$num")"
  rule_count="$(cfg '.branch_rules // [] | length')"
  for ((i = 0; i < rule_count; i++)); do
    label="$(cfg ".branch_rules[$i].label")"
    if printf '%s\n' "$labels" | grep -qxF "$label"; then cfg ".branch_rules[$i].base"; return; fi
  done
  local b; b="$(cfg '.base_branch // ""')"
  echo "${b:-$DEFAULT_BRANCH}"
}

# set_output <name> (value on stdin): multi-line safe GITHUB_OUTPUT write.
set_output() {
  local delim="EOF_$(openssl rand -hex 8)"
  { echo "$1<<$delim"; cat; echo; echo "$delim"; } >> "$GITHUB_OUTPUT"
}

# Commands an implementer may run without asking: from the repo config.
allowed_commands() { cfg_list '.allow_commands' | sed 's/.*/Bash(&)/' | paste -sd, -; }

# render <number>: an issue or PR (title, body, labels, comments) as Markdown, for prompts.
render() {
  gh issue view "$1" -R "$REPO" --json number,title,body,author,labels,comments | jq -r '
    "### #\(.number): \(.title)",
    "Author: @\(.author.login) · Labels: \([.labels[].name] | join(", ") | if . == "" then "none" else . end)",
    "",
    (.body // "" | if . == "" then "(no description)" else . end),
    "",
    (if (.comments | length) > 0 then "#### Comments" else empty end),
    (.comments[] | "", "**@\(.author.login)** (\(.createdAt[:16])):", .body)'
}

needs_human() {
  local num="$1" why="$2"
  set_state "$num" needs-human
  printf '%s needs a person: %s' "$(mentions)" "$why" | comment "$num" needs-human
}

# Commits foreman makes carry this identity.
GIT_BOT=(-c user.name="foreman[bot]" -c user.email="41898282+github-actions[bot]@users.noreply.github.com")

# pr_mergeable <pr>: MERGEABLE, CONFLICTING or UNKNOWN. GitHub works this out lazily
# (right after a merge it says UNKNOWN), so ask a few times.
pr_mergeable() {
  local m i
  for i in 1 2 3 4 5 6 7 8; do
    m="$(gh pr view "$1" -R "$REPO" --json mergeable -q .mergeable)"
    [ "$m" != UNKNOWN ] && break
    sleep 8
  done
  echo "$m"
}

CONFLICT_NOTE="This branch conflicts with its base. Resolve the merge conflicts."

# sync_or_review <pr>: someone asked foreman to pick a PR back up. Conflicts go to
# the fixer first (it merges the base and resolves them); otherwise review again.
sync_or_review() {
  if [ "$(pr_mergeable "$1")" = CONFLICTING ]; then
    printf 'This PR conflicts with its base. Foreman will merge the base in and resolve the conflicts.' | comment "$1" ack
    dispatch fix "$1" 0 "$CONFLICT_NOTE"
  else
    dispatch review "$1" 1
  fi
}

# sweep_conflicts [merged_pr]: after something merges, send every other open foreman PR
# that now conflicts back to the fixer.
sweep_conflicts() {
  local pr
  for pr in $(gh pr list -R "$REPO" --state open --json number,headRefName,labels \
      -q '.[] | select(.headRefName | startswith("foreman/issue-"))
                | select([.labels[].name] | index("foreman:stopped") | not) | .number'); do
    [ "$(pr_mergeable "$pr")" = CONFLICTING ] || continue
    printf '%s merged and this PR now conflicts with it. Foreman will merge the base in and resolve the conflicts.' \
      "${1:+#$1}" | sed 's/^ merged/The base changed/' | comment "$pr" ack
    dispatch fix "$pr" 0 "$CONFLICT_NOTE"
  done
}
