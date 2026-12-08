#!/usr/bin/env bash
# Run the repo's verify checks (from .github/foreman.yml) against the current checkout.
#   verify.sh <base-branch>
# Writes $RUNNER_TEMP/verify.md (a summary table + failure log tails) and prints passed|failed.
# A check with `paths:` only runs when the change touches one of those path prefixes.
# Checks never change what gets committed: the working tree is reset afterwards.
source "$FOREMAN_HOME/scripts/lib.sh"

base="$1"
out="$RUNNER_TEMP/verify.md"
logs="$RUNNER_TEMP/verify"
mkdir -p "$logs"

changed="$( { git diff --name-only "origin/$base...HEAD" 2>/dev/null; git status --porcelain | cut -c4-; } | sort -u)"

touches() { # touches <json-array-of-prefixes>
  local p
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    printf '%s\n' "$changed" | grep -q "^${p}" && return 0
  done < <(jq -r '.[]' <<<"$1")
  return 1
}

status=passed ran=0
rows="" tails=""
checks="$(yq -o=json '.verify // []' "$FOREMAN_CONFIG")"
n="$(jq length <<<"$checks")"

for ((i = 0; i < n; i++)); do
  c="$(jq -c ".[$i]" <<<"$checks")"
  name="$(jq -r .name <<<"$c")"
  run="$(jq -r .run <<<"$c")"
  paths="$(jq -c '.paths // empty' <<<"$c")"
  if [ -n "$paths" ] && ! touches "$paths"; then
    rows+="| $name | skipped (not touched) | |"$'\n'; continue
  fi
  ran=$((ran + 1))
  log="$logs/$i.log"
  start=$SECONDS
  (
    while IFS= read -r kv; do [ -n "$kv" ] && export "$kv"; done < <(jq -r '(.env // {}) | to_entries[] | "\(.key)=\(.value)"' <<<"$c")
    export GITHUB_TOKEN="${PACKAGES_TOKEN:-}" CI=true
    timeout 25m bash -eo pipefail -c "$run"
  ) >"$log" 2>&1 && ok=1 || ok=0
  secs=$((SECONDS - start))
  if [ $ok = 1 ]; then
    rows+="| $name | ✅ passed | ${secs}s |"$'\n'
  else
    status=failed
    rows+="| $name | ❌ failed | ${secs}s |"$'\n'
    tails+=$'\n'"<details><summary>$name: last 60 lines</summary>"$'\n\n```\n'"$(tail -60 "$log")"$'\n```\n</details>\n'
  fi
done

[ "$ran" = 0 ] && status=none

{
  echo "**Checks: $status**"
  echo
  echo "| Check | Result | Time |"
  echo "|---|---|---|"
  printf '%s' "$rows"
  printf '%s' "$tails"
} > "$out"

# Undo anything the checks wrote (build output, lockfile churn) so only the agent's edits get committed.
git reset -q --hard HEAD
git clean -fdq

echo "$status"
