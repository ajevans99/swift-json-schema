#!/usr/bin/env bash

# Informational wall-clock, CPU and malloc tables for one benchmark target.
# Timing is never gated; the allocation gate is benchmark_thresholds.py compare.

set -euo pipefail

if [[ $# -ne 1 ]]; then
  echo "usage: $0 <benchmark-target>" >&2
  exit 64
fi

readonly target="$1"
readonly script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly benchmark_dir="${script_dir}/.."
readonly report_file="$(mktemp)"
trap 'rm -f "$report_file"' EXIT

set +e
(
  cd "$benchmark_dir"
  swift package --disable-automatic-resolution benchmark \
    --target "$target" \
    --format markdown \
    --path stdout \
    --no-progress
) 2>&1 | tee "$report_file"
status=${PIPESTATUS[0]}
set -e

if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then
  {
    echo "## ${target} (informational timing)"
    echo
    echo "Wall-clock and CPU values vary on shared runners and are not gated."
    echo
    cat "$report_file"
  } >> "$GITHUB_STEP_SUMMARY"
fi

exit "$status"
