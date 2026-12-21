#!/usr/bin/env bash
# Prints one line per test in tests/smoke.sh: "<test function> <services it covers...>".
# A test is a t_* function with a "# covers: svc svc" comment on the line above it.
set -euo pipefail
awk '
  /^# covers:/ { sub(/^# covers:[ \t]*/, ""); covers = $0; next }
  /^t_[a-z0-9_]+\(\)/ { name = $1; sub(/\(\).*/, "", name); if (covers != "") print name, covers; covers = "" }
' "$(dirname "$0")/smoke.sh"
