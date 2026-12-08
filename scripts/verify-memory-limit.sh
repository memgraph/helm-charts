#!/usr/bin/env bash
set -euo pipefail

# Asserts that each chart passes Memgraph a --memory-limit of 90% of the pod's
# container memory limit, so Memgraph refuses queries before the kernel kills the
# container, and that it leaves a --memory-limit the user sets alone.

STANDALONE="charts/memgraph"
HA="charts/memgraph-high-availability"

failures=0

limits() {
  local rendered
  rendered="$(helm template test "$@" 2>/dev/null)" || { echo "render failed"; return; }
  grep -o -- '--memory-limit=[0-9]*' <<<"$rendered" | sort | uniq -c | awk '{printf "%s%sx%s", sep, $1, $2; sep=" "}'
}

check() {
  local desc="$1" expected="$2" actual="$3"
  if [[ "$actual" == "$expected" ]]; then
    echo "ok       ${desc} (${actual})"
  else
    echo "NOT OK   ${desc}: expected '${expected}', got '${actual}'" >&2
    failures=$((failures + 1))
  fi
}

check "standalone without a container limit sets none" "" "$(limits "$STANDALONE")"
check "standalone derives 90% of 2Gi" "1x--memory-limit=1843" "$(limits "$STANDALONE" --set resources.limits.memory=2Gi)"
check "standalone derives 90% of 2G" "1x--memory-limit=1716" "$(limits "$STANDALONE" --set resources.limits.memory=2G)"
check "standalone derives 90% of 1.5Gi" "1x--memory-limit=1382" "$(limits "$STANDALONE" --set resources.limits.memory=1.5Gi)"
check "standalone derives 90% of 512Mi" "1x--memory-limit=460" "$(limits "$STANDALONE" --set resources.limits.memory=512Mi)"
check "standalone derives 90% of a byte count" "1x--memory-limit=921" "$(limits "$STANDALONE" --set resources.limits.memory=1073741824)"
check "standalone keeps the user's --memory-limit" "1x--memory-limit=1000" \
  "$(limits "$STANDALONE" --set resources.limits.memory=2Gi --set-json 'memgraphConfig=["--memory-limit=1000"]')"
for flag in --memory_limit=1000 -memory-limit=1000 -memory_limit=1000; do
  check "standalone keeps the user's ${flag%%=*}" "" \
    "$(limits "$STANDALONE" --set resources.limits.memory=2Gi --set-json "memgraphConfig=[\"${flag}\"]")"
done
check "standalone keeps the user's --memory-limit given as two args" "" \
  "$(limits "$STANDALONE" --set resources.limits.memory=2Gi --set-json 'memgraphConfig=["--memory-limit","1000"]')"
check "standalone refuses a quantity it cannot read" "1" \
  "$(helm template test "$STANDALONE" --set resources.limits.memory=2gb 2>&1 | grep -c 'Cannot read the container memory limit "2gb"; set --memory-limit in memgraphConfig instead.' || true)"
check "standalone without resources.limits sets none" "" "$(limits "$STANDALONE" --set resources.limits=null)"

check "HA without container limits sets none" "" "$(limits "$HA")"
check "HA refuses a quantity it cannot read" "1" \
  "$(helm template test "$HA" --set resources.data.limits.memory=4gb 2>&1 | grep -c 'Cannot read the container memory limit "4gb" in resources.data; set --memory-limit in the instance.s args instead.' || true)"
check "HA derives 90% for data and coordinator pods" "2x--memory-limit=3686 3x--memory-limit=921" \
  "$(limits "$HA" --set resources.coordinators.limits.memory=1Gi --set resources.data.limits.memory=4Gi)"

user_limit="$(mktemp)"
trap 'rm -f "$user_limit"' EXIT
awk '/^data:/ {in_data = 1} in_data && !done && /--storage-snapshot-on-exit=false/ {print; print "      - \"--memory-limit=1000\""; done = 1; next} {print}' \
  "$HA/values.yaml" >"$user_limit"
check "HA keeps a data instance's --memory-limit" "1x--memory-limit=1000 1x--memory-limit=3686 3x--memory-limit=921" \
  "$(limits "$HA" -f "$user_limit" --set resources.coordinators.limits.memory=1Gi --set resources.data.limits.memory=4Gi)"

awk '/^coordinators:/ {in_coordinators = 1} in_coordinators && !done && /^    args: \[\]$/ {print "    args: [\"--memory-limit\", \"500\"]"; done = 1; next} {print}' \
  "$HA/values.yaml" >"$user_limit"
check "HA keeps a coordinator's --memory-limit given as two args" "2x--memory-limit=3686 2x--memory-limit=921" \
  "$(limits "$HA" -f "$user_limit" --set resources.coordinators.limits.memory=1Gi --set resources.data.limits.memory=4Gi)"

if ((failures > 0)); then
  echo "${failures} check(s) failed" >&2
  exit 1
fi
echo "All memory-limit assertions passed."
