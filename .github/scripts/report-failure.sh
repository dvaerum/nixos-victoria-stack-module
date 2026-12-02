#!/usr/bin/env bash
# Make a failed weekly bump visible (docs/decisions/0035): open an issue, or
# comment on the one that is already open, with the run's URL.
# Env: GH_TOKEN, GH_REPO  as `gh` expects
#      RUN_URL            URL of the failed workflow run
#      NEEDS_JSON         optional, `toJSON(needs)`: names the failed jobs
#      FAILED_PACKAGES    optional, space-separated packages whose nix-update failed
set -euo pipefail

title="Weekly dependency bump failed"
body="The scheduled dependency bump failed: ${RUN_URL:?}"

if [ -n "${NEEDS_JSON:-}" ]; then
  failed_jobs=$(jq -r 'to_entries | map(select(.value.result == "failure") | .key) | join(", ")' <<<"$NEEDS_JSON")
  [ -z "$failed_jobs" ] || body+=$'\n\n'"Failed jobs: ${failed_jobs}"
fi
if [ -n "${FAILED_PACKAGES:-}" ]; then
  body+=$'\n\n'"\`nix-update --flake <package> --build\` failed for: ${FAILED_PACKAGES}."
  body+=" A patch under \`packages/<package>/\` most likely no longer applies to the new upstream release and needs rebasing; the job log shows the failing hunk."
fi

# Exact-title match on top of the search, which is fuzzy.
existing=$(gh issue list --state open --search "\"$title\" in:title" \
  --json number,title --jq "map(select(.title == \"$title\")) | .[0].number // empty")

if [ -n "$existing" ]; then
  gh issue comment "$existing" --body "$body"
else
  gh issue create --title "$title" --body "$body"
fi
