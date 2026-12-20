#!/bin/bash
#
# stale_pins.sh against a fake gh, at a fixed time: what counts as stale
# (the day limits are exclusive), which run conclusions count as broken,
# and when the issue is opened, updated or closed.
#
# Usage: tests/stale_pins.sh

# The expected findings quote literal Markdown backticks, not commands.
# shellcheck disable=SC2016
set -euo pipefail

readonly SCRIPT="${BASH_SOURCE[0]%/*}/../scripts/stale_pins.sh"
readonly NOW_ISO="2026-12-20T00:00:00Z"

# shellcheck source=image/lib/log.sh
source "${BASH_SOURCE[0]%/*}/../image/lib/log.sh"

WORK=""
NOW=""
FAILED=0

#######################################
# Record one check.
# Globals:
#   FAILED (set on failure)
# Arguments:
#   Description, then the command; the check passes when it succeeds.
#######################################
check() {
  local description="$1"
  shift
  if "$@"; then
    log::ok "${description}"
  else
    log::error "${description}"
    FAILED=1
  fi
}

#######################################
# Succeed when a string matches an extended regular expression.
# Arguments:
#   The string, the expression.
#######################################
matches() {
  [[ "$1" =~ $2 ]]
}

#######################################
# Print an ISO 8601 time some days before NOW.
# Globals:
#   NOW
# Arguments:
#   Days.
#######################################
days_ago() {
  jq -rn --argjson t "$((NOW - $1 * 86400))" '$t | todateiso8601'
}

#######################################
# Set up what the fake gh answers: everything fresh, no open issue.
# Globals:
#   WORK
#######################################
fresh() {
  rm -f "${WORK}/actions.log"
  printf '[{"number":1,"title":"build(deps): x","url":"u","createdAt":"%s"}]' \
    "$(days_ago 3)" >"${WORK}/prs.json"
  printf '[{"tagName":"v0.12.7","publishedAt":"%s"}]' "$(days_ago 2)" \
    >"${WORK}/releases.json"
  echo '[{"conclusion":"success","url":"u","displayTitle":"t"}]' \
    >"${WORK}/run-release.yml.json"
  cp "${WORK}/run-release.yml.json" "${WORK}/run-weekly-rebuild.yml.json"
  echo '[]' >"${WORK}/issues.json"
}

#######################################
# Run stale_pins.sh with the fake gh.
# Globals:
#   WORK, NOW, SCRIPT
# Outputs:
#   Its STDERR (the log), then the issue actions it took.
#######################################
run_check() {
  env PATH="${WORK}/bin:${PATH}" FAKE_DIR="${WORK}" NOW="${NOW}" \
    TOOLCHAIN_LOG_COLOR=never GITHUB_RUN_ID="" "${SCRIPT}" 2>&1
  cat "${WORK}/actions.log" 2>/dev/null || true
}

main() {
  local r
  WORK="$(mktemp -d)"
  trap 'rm -rf -- "${WORK}"' EXIT
  NOW="$(jq -rn --arg t "${NOW_ISO}" '$t | fromdateiso8601')"
  mkdir -p "${WORK}/bin"
  cat >"${WORK}/bin/gh" <<'EOF'
#!/bin/bash
d="${FAKE_DIR}"
case "$1 $2" in
  "pr list") cat "${d}/prs.json" ;;
  "release list") cat "${d}/releases.json" ;;
  "run list")
    while [[ $# -gt 0 ]]; do [[ $1 == --workflow ]] && wf="$2"; shift; done
    cat "${d}/run-${wf}.json" ;;
  "issue list") cat "${d}/issues.json" ;;
  "label create") ;;
  "issue "*) echo "$*" >>"${d}/actions.log" ;; # create, edit, close
  *) echo "fake gh: unexpected: $*" >&2; exit 1 ;;
esac
EOF
  chmod +x "${WORK}/bin/gh"

  fresh
  r="$(run_check)"
  check "everything fresh, no issue: nothing to do" \
    matches "${r}" "nothing is stale"
  check "  and no issue action" [ ! -e "${WORK}/actions.log" ]

  fresh
  printf '[{"number":95,"title":"t","url":"u","createdAt":"%s"}]' \
    "$(days_ago 14)" >"${WORK}/prs.json"
  r="$(run_check)"
  check "a Renovate PR 14 days old isn't stale yet" \
    matches "${r}" "nothing is stale"

  fresh
  printf '[{"number":95,"title":"t","url":"u","createdAt":"%s"}]' \
    "$(days_ago 15)" >"${WORK}/prs.json"
  r="$(run_check)"
  check "a Renovate PR 15 days old opens the issue" \
    matches "${r}" "issue create .*--label stale-pins"
  check "  naming the PR and its age" matches "${r}" "#95\]\(u\) is 15 days old"

  fresh
  echo '[{"number":7}]' >"${WORK}/issues.json"
  printf '[{"tagName":"v0.12.7","publishedAt":"%s"}]' "$(days_ago 11)" \
    >"${WORK}/releases.json"
  r="$(run_check)"
  check "a release 11 days old updates the open issue" \
    matches "${r}" "issue edit 7 .*v0.12.7, is 11 days old"

  fresh
  echo '[]' >"${WORK}/releases.json"
  r="$(run_check)"
  check "no release at all is a finding" \
    matches "${r}" "There is no GitHub Release yet"

  fresh
  echo '[{"conclusion":"startup_failure","url":"u","displayTitle":"t"}]' \
    >"${WORK}/run-weekly-rebuild.yml.json"
  r="$(run_check)"
  check "a weekly rebuild that never started is a finding" \
    matches "${r}" 'weekly-rebuild.yml` run on main ended in `startup_failure'

  fresh
  echo '[{"conclusion":"failure","url":"u","displayTitle":"t"}]' \
    >"${WORK}/run-release.yml.json"
  r="$(run_check)"
  check "a failed release run is a finding" \
    matches "${r}" 'release.yml` run on main ended in `failure'

  fresh
  echo '[{"conclusion":"cancelled","url":"u","displayTitle":"t"}]' \
    >"${WORK}/run-release.yml.json"
  r="$(run_check)"
  check "a cancelled (replaced) release run isn't" \
    matches "${r}" "nothing is stale"

  fresh
  echo '[{"number":7}]' >"${WORK}/issues.json"
  r="$(run_check)"
  check "everything fresh again closes the issue" \
    matches "${r}" "issue close 7 --comment Everything is fresh again"

  if [[ "${FAILED}" -ne 0 ]]; then
    log::error "stale pins tests failed"
    return 1
  fi
  log::ok "stale pins tests passed"
}

main "$@"
