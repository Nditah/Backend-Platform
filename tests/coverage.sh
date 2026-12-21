#!/usr/bin/env bash
# Service coverage: which services in docker-compose.yml are exercised by a test in tests/smoke.sh.
# (This repo is infrastructure, so "coverage" means services tested, not lines of code.)
#
# Usage: tests/coverage.sh        COVERAGE_MIN=90 tests/coverage.sh   (default minimum: 100)
# Fails when coverage is below the minimum, or when a test names a service that no longer exists.
set -euo pipefail
cd "$(dirname "$0")/.."

min="${COVERAGE_MIN:-100}"
mapfile -t services < <(docker compose --profile '*' config --services 2>/dev/null | sort)
(( ${#services[@]} > 0 )) || { echo "could not read services from docker-compose.yml" >&2; exit 2; }

declare -A tests_for
stale=()
while read -r fn covers; do
  for s in $covers; do
    tests_for[$s]+="${fn#t_} "
    [[ " ${services[*]} " == *" $s "* ]] || stale+=("$fn -> $s")
  done
done < <(tests/registry.sh)

covered=0
rows=""
printf '%-18s %s\n' SERVICE TESTS
for s in "${services[@]}"; do
  if [[ -n "${tests_for[$s]:-}" ]]; then
    covered=$((covered + 1))
    printf '%-18s ✓ %s\n' "$s" "${tests_for[$s]}"
    rows+="| \`$s\` | ✅ ${tests_for[$s]} |"$'\n'
  else
    printf '%-18s ✗ not tested\n' "$s"
    rows+="| \`$s\` | ❌ not tested |"$'\n'
  fi
done

total=${#services[@]}
pct=$((covered * 100 / total))
echo
echo "service coverage: $covered/$total = ${pct}% (minimum ${min}%)"
for entry in "${stale[@]}"; do echo "stale annotation (service not in compose): $entry" >&2; done

if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then
  {
    echo "### Service test coverage: ${pct}% (${covered}/${total})"
    echo "| service | tests |"
    echo "|---|---|"
    printf '%s' "$rows"
  } >>"$GITHUB_STEP_SUMMARY"
fi

(( ${#stale[@]} == 0 )) && (( pct >= min ))
