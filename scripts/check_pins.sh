#!/bin/bash
#
# Check that a Dockerfile pulls nothing by tag alone (`make lint`):
#   - the `# syntax=` frontend is pinned by digest (BuildKit runs it);
#   - every FROM is an earlier stage, an image pinned by digest, or an ARG
#     whose default is one (the base image);
#   - every --from= and mount from= names an earlier stage.
# Renovate keeps the digests current.
#
# Usage: check_pins.sh [Dockerfile]

set -euo pipefail

readonly DIGEST_RE='@sha256:[0-9a-f]{64}$'
readonly ARG_RE='^ARG ([A-Za-z_][A-Za-z0-9_]*)=(.*)$'
readonly ARG_REF_RE='^\$\{([A-Za-z_][A-Za-z0-9_]*)\}$'
readonly FROM_RE='^FROM (--platform=[^ ]+ )?([^ ]+)( [Aa][Ss] ([^ ]+))?$'
# COPY --from=<stage>, RUN --mount=...,from=<stage>
readonly STAGE_REF_RE='(--|[=,])from=([^ ,]+)'

# shellcheck source=image/lib/log.sh
source "${BASH_SOURCE[0]%/*}/../image/lib/log.sh"

#######################################
# Check every image reference of a Dockerfile.
# Arguments:
#   The Dockerfile (default: Dockerfile).
# Outputs:
#   Each unpinned reference, or OK, to STDERR.
# Returns:
#   1 when a reference isn't pinned.
#######################################
main() {
  local file="${1:-Dockerfile}"
  local line image stage ref lineno=0
  local -i failed=0
  local -A arg_default=() stages=()

  while IFS= read -r line || [[ -n "${line}" ]]; do
    lineno=$((lineno + 1))
    if [[ "${lineno}" -eq 1 && "${line}" == "# syntax="* ]]; then
      if [[ ! "${line#\# syntax=}" =~ ${DIGEST_RE} ]]; then
        log::error "${file}:1: the syntax frontend isn't pinned by digest"
        failed=1
      fi
    elif [[ "${line}" =~ ${ARG_RE} ]]; then
      arg_default["${BASH_REMATCH[1]}"]="${BASH_REMATCH[2]}"
    elif [[ "${line}" =~ ${FROM_RE} ]]; then
      image="${BASH_REMATCH[2]}"
      stage="${BASH_REMATCH[4]}"
      if [[ "${image}" =~ ${ARG_REF_RE} ]]; then
        image="${arg_default[${BASH_REMATCH[1]}]:-}"
      fi
      if [[ -z "${image}" ]]; then
        log::error "${file}:${lineno}: FROM an ARG without a default"
        failed=1
      elif [[ -n "${stages[${image}]:-}" || "${image}" =~ ${DIGEST_RE} ]]; then
        : # an earlier stage, or pinned
      else
        log::error "${file}:${lineno}: FROM ${image}" \
          "isn't a stage or pinned by digest"
        failed=1
      fi
      if [[ -n "${stage}" ]]; then
        stages["${stage}"]=1
      fi
    fi
    while [[ "${line}" =~ ${STAGE_REF_RE} ]]; do
      ref="${BASH_REMATCH[2]}"
      if [[ -z "${stages[${ref}]:-}" ]]; then
        log::error "${file}:${lineno}: from=${ref} isn't an earlier stage"
        failed=1
      fi
      line="${line/"${BASH_REMATCH[0]}"/}"
    done
  done <"${file}"

  if [[ "${failed}" -ne 0 ]]; then
    log::error "pin each image by digest (Renovate keeps digests current)"
    return 1
  fi
  log::ok "${file}: every image is a stage or pinned by digest"
}

main "$@"
