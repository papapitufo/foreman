#!/usr/bin/env bash
# Load the repo's .github/foreman.yml and say which toolchains it wants.
# Runs right after the default branch is checked out, before any PR branch.
set -euo pipefail
src=.github/foreman.yml
if [ ! -f "$src" ]; then echo "::error::$src is missing in this repo"; exit 1; fi
# Freeze the config from the default branch now, so an agent's branch can never
# change its own verify commands or permissions.
cp "$src" "$RUNNER_TEMP/foreman.yml"
echo "FOREMAN_CONFIG=$RUNNER_TEMP/foreman.yml" >> "$GITHUB_ENV"
echo "java=$(yq '.setup.java // ""' "$src")" >> "$GITHUB_OUTPUT"
echo "node=$(yq '.setup.node // ""' "$src")" >> "$GITHUB_OUTPUT"
echo "java_cache=$(yq '.setup.java_cache // ""' "$src")" >> "$GITHUB_OUTPUT"
