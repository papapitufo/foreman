#!/usr/bin/env bash
# One-time setup of a repo for foreman:   scripts/bootstrap.sh owner/repo
# Creates the labels and lets Actions open PRs. Doesn't touch code or secrets.
set -euo pipefail
repo="$1"

label() { gh label create "$1" -R "$repo" --color "$2" --description "$3" --force >/dev/null; echo "label $1"; }
label foreman                   5319e7 "Hand this issue to foreman"
label foreman:triaging          c5def5 "foreman: reading the ticket"
label foreman:planning          c5def5 "foreman: writing the plan"
label needs-info                d93f0b "foreman: waiting on the author"
label foreman:not-code          cfd3d7 "foreman: not a code change, left for a person"
label foreman:planned           c5def5 "foreman: plan posted"
label foreman:awaiting-approval fbca04 "foreman: plan waits for /approve"
label foreman:building          1d76db "foreman: implementing"
label foreman:pr-open           1d76db "foreman: PR opened"
label foreman:in-review         1d76db "foreman: under review"
label foreman:changes-requested e99695 "foreman: reviewer asked for changes"
label foreman:approved          0e8a16 "foreman: reviewer approved"
label foreman:merged            0e8a16 "foreman: merged"
label needs-human               b60205 "foreman: stuck, needs a person"
label foreman:stopped           000000 "foreman: stopped by /stop"
label auto-merge                0e8a16 "Merge without asking once foreman approves"
label P0 b60205 "Production broken, data loss, active security hole"
label P1 d93f0b "Real bug users hit, or unexploited security problem"
label P2 fbca04 "Normal feature work, minor bugs"
label P3 c2e0c6 "Polish, someday"

# Let GITHUB_TOKEN open PRs (keeps the repo's default token permission as it is).
# Needs admin on the repo; an organization can also lock this setting.
cur="$(gh api "repos/$repo/actions/permissions/workflow" -q .default_workflow_permissions 2>/dev/null || true)"
if [ -n "$cur" ] && gh api -X PUT "repos/$repo/actions/permissions/workflow" \
     -f default_workflow_permissions="$cur" -F can_approve_pull_request_reviews=true >/dev/null 2>&1; then
  echo "actions may open PRs"
else
  echo "COULD NOT allow Actions to open PRs. Turn on 'Allow GitHub Actions to create and approve pull requests'"
  echo "  in Settings > Actions > General (for an organization repo, the organization's setting must allow it too)."
fi

secrets="$(gh secret list -R "$repo" 2>/dev/null || true)"
if grep -qE '^(CLAUDE_CODE_OAUTH_TOKEN|ANTHROPIC_API_KEY)\b' <<<"$secrets"; then
  echo "Claude credential is set"
else
  echo "MISSING Claude credential. Either:"
  echo "  claude setup-token, then: gh secret set CLAUDE_CODE_OAUTH_TOKEN -R $repo   (uses your Claude plan)"
  echo "  gh secret set ANTHROPIC_API_KEY -R $repo                                  (pay per use)"
fi
