#!/usr/bin/env bash
# A stage crashed. Park the ticket for a person instead of leaving it half-way.
source "$FOREMAN_HOME/scripts/lib.sh"
[ -n "${NUMBER:-}" ] || exit 0
needs_human "$NUMBER" "the $STAGE step failed. See the [run]($RUN_URL). Fix the cause, then comment \`/foreman\` on the issue (or \`/review\` on the PR) to retry."
