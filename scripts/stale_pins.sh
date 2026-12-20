#!/bin/bash
#
# Raise one issue when the pins stop moving, and close it once they move
# again (stale-pins.yml, daily). Each of these is a finding:
#   - an open Renovate PR older than RENOVATE_MAX_DAYS;
#   - a latest GitHub Release older than RELEASE_MAX_DAYS (the weekly
#     rebuild publishes one every Monday), or none at all;
#   - a last completed run of release.yml or weekly-rebuild.yml on main
#     that failed, including a run that never started (startup_failure).
# Findings update the open issue labeled LABEL, or create it; none closes
# it. Needs gh with access to the repository (GH_TOKEN in CI) and jq.
#
# Usage: stale_pins.sh

set -euo pipefail

readonly LABEL="stale-pins"
readonly TITLE="Pins are stale or releases are failing"
readonly RENOVATE_MAX_DAYS="${RENOVATE_MAX_DAYS:-14}"
readonly RELEASE_MAX_DAYS="${RELEASE_MAX_DAYS:-10}"
readonly -a WORKFLOWS=(release.yml weekly-rebuild.yml)
# Run conclusions that mean the pipeline is broken (not success, skipped or a
# cancelled run that a newer one replaced).
readonly BROKEN='["failure", "startup_failure", "timed_out"]'

# shellcheck source=image/lib/log.sh
source "${BASH_SOURCE[0]%/*}/../image/lib/log.sh"

#######################################
# Print every finding as a Markdown list item.
# Globals:
#   RENOVATE_MAX_DAYS, RELEASE_MAX_DAYS, WORKFLOWS, BROKEN, NOW (optional:
#   the current time as a Unix timestamp, for tests)
# Outputs:
#   The findings to STDOUT, or nothing.
#######################################
findings() {
  local now wf
  now="${NOW:-$(date +%s)}"

  gh pr list --author app/renovate --state open \
    --json number,title,url,createdAt \
    | jq -r --argjson now "${now}" --argjson max "${RENOVATE_MAX_DAYS}" '
      .[] | ((($now - (.createdAt | fromdateiso8601)) / 86400) | floor) as $d
      | select($d > $max)
      | "- Renovate PR [#\(.number)](\(.url)) is \($d) days old: \(.title)"'

  # Newest first; [] when there is none (an API error still fails the script).
  gh release list --exclude-drafts --exclude-pre-releases --limit 1 \
    --json tagName,publishedAt \
    | jq -r --argjson now "${now}" --argjson max "${RELEASE_MAX_DAYS}" '
      if length == 0 then "- There is no GitHub Release yet" else
        .[0] | ((($now - (.publishedAt | fromdateiso8601)) / 86400) | floor)
        as $d | select($d > $max)
        | "- The latest release, \(.tagName), is \($d) days old"
          + " (the weekly rebuild publishes one every Monday)"
      end'

  for wf in "${WORKFLOWS[@]}"; do
    gh run list --workflow "${wf}" --branch main --status completed \
      --limit 1 --json conclusion,url,displayTitle \
      | jq -r --arg wf "${wf}" --argjson broken "${BROKEN}" '
        .[] | select(.conclusion as $c | $broken | index($c))
        | "- The last `\($wf)` run on main ended in `\(.conclusion)`:"
          + " [\(.displayTitle)](\(.url))"'
  done
}

#######################################
# Update, open or close the issue to match the findings.
# Globals:
#   LABEL, TITLE, GITHUB_SERVER_URL, GITHUB_REPOSITORY, GITHUB_RUN_ID
# Outputs:
#   What it did, to STDERR.
#######################################
main() {
  local found issue body run=""
  if [[ -n "${GITHUB_RUN_ID:-}" ]]; then
    run=" by [this run](${GITHUB_SERVER_URL}/${GITHUB_REPOSITORY}"
    run+="/actions/runs/${GITHUB_RUN_ID})"
  fi
  found="$(findings)"
  issue="$(gh issue list --label "${LABEL}" --state open --json number \
    | jq -r '.[0].number // empty')"

  if [[ -z "${found}" ]]; then
    if [[ -n "${issue}" ]]; then
      gh issue close "${issue}" \
        --comment "Everything is fresh again (checked${run})."
      log::ok "closed #${issue}: everything is fresh again"
    else
      log::ok "nothing is stale"
    fi
    return 0
  fi

  log::warn "findings:"$'\n'"${found}"
  body="Checked${run}. This issue closes itself once nothing is stale."
  body+=$'\n\n'"${found}"
  if [[ -n "${issue}" ]]; then
    gh issue edit "${issue}" --body "${body}" >/dev/null
    log::info "updated #${issue}"
  else
    gh label create "${LABEL}" --color d93f0b --force \
      --description "Renovate PRs or releases are stalled" >/dev/null
    gh issue create --title "${TITLE}" --label "${LABEL}" --body "${body}" \
      >/dev/null
    log::info "opened an issue labeled ${LABEL}"
  fi
}

main "$@"
