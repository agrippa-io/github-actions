#!/usr/bin/env bash
# Shared by check-trusted-publishing.sh and setup-trusted-publishing.sh: turn an
# argument into the package, the repo and the workflow file of its trusted
# publisher. An argument is a package name (looked up in trusted-publishers.txt,
# else its repo has the same name and the workflow is release.yml) or an
# explicit <package>=<repo>[:<workflow file>].
# Sets TP_PKG, TP_REPO, TP_WORKFLOW. Needs WORKFLOW (the default file).
# shellcheck shell=bash

TP_MAP="${TRUSTED_PUBLISHERS_FILE:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/trusted-publishers.txt}"

# Every "<package>=<repo>[:<workflow>]" line of the map, comments and blanks dropped.
tp_map_lines() {
  [ -f "$TP_MAP" ] || return 0
  grep -vE '^[[:space:]]*(#|$)' "$TP_MAP" || true
}

tp_resolve() {
  local spec="$1" line rest
  if [[ "$spec" != *=* ]]; then
    line="$(tp_map_lines | grep -E "^${spec}=" | head -1 || true)"
    [ -n "$line" ] && spec="$line"
  fi
  TP_PKG="${spec%%=*}"
  TP_REPO="$TP_PKG"
  TP_WORKFLOW="$WORKFLOW"
  if [[ "$spec" == *=* ]]; then
    rest="${spec#*=}"
    TP_REPO="${rest%%:*}"
    [[ "$rest" == *:* ]] && TP_WORKFLOW="${rest#*:}"
  fi
  [ -n "$TP_PKG" ] && [ -n "$TP_REPO" ] && [ -n "$TP_WORKFLOW" ]
}
