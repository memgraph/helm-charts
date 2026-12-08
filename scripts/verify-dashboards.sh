#!/usr/bin/env bash
set -euo pipefail

# Asserts which Memgraph Grafana dashboards each chart provisions. They query
# Memgraph's OpenMetrics names, which only a direct scrape collects, so they
# render only with scrapeMemgraphDirectly=true. Also checks that every dashboard
# is valid JSON, and that the queries and memory dashboards are the same in both
# charts.

STANDALONE="charts/memgraph"
HA="charts/memgraph-high-availability"
ENABLED=(--set prometheus.grafanaDashboard.enabled=true)
DIRECT=(--set scrapeMemgraphDirectly=true)

failures=0

# Prints the data key of every Memgraph dashboard ConfigMap the chart renders.
dashboards() {
  local chart="$1" rendered
  shift
  rendered="$(helm template test "$chart" "$@")" || { echo "render failed"; return; }
  { grep -oE '^  memgraph-[0-9]+-[a-z-]+\.json' <<<"$rendered" || true; } | tr -d ' ' | sort | paste -sd' ' -
}

check() {
  local desc="$1" expected="$2" actual="$3"
  if [[ "$actual" == "$expected" ]]; then
    echo "ok       ${desc}"
  else
    echo "NOT OK   ${desc}: expected '${expected}', got '${actual}'" >&2
    failures=$((failures + 1))
  fi
}

for file in "$STANDALONE"/dashboards/memgraph-*.json "$HA"/dashboards/memgraph-*.json; do
  [[ -e "$file" ]] || continue
  python3 -c 'import json, sys; json.load(open(sys.argv[1]))' "$file" \
    || { echo "NOT OK   ${file} is not valid JSON" >&2; failures=$((failures + 1)); }
done

for name in memgraph-3-queries.json memgraph-4-memory.json; do
  cmp -s "$STANDALONE/dashboards/$name" "$HA/dashboards/$name" \
    || { echo "NOT OK   ${name} differs between the charts" >&2; failures=$((failures + 1)); }
done

check "HA provisions the five dashboards" \
  "memgraph-0-executive-summary.json memgraph-1-topology.json memgraph-2-replication.json memgraph-3-queries.json memgraph-4-memory.json" \
  "$(dashboards "$HA" "${ENABLED[@]}" "${DIRECT[@]}")"
check "standalone provisions its own executive summary, queries, and memory" \
  "memgraph-0-executive-summary-standalone.json memgraph-3-queries.json memgraph-4-memory.json" \
  "$(dashboards "$STANDALONE" "${ENABLED[@]}" "${DIRECT[@]}")"

for chart in "$STANDALONE" "$HA"; do
  check "${chart} provisions none through the exporter" "" "$(dashboards "$chart" "${ENABLED[@]}")"
  check "${chart} provisions none unless enabled" "" "$(dashboards "$chart" "${DIRECT[@]}")"
done

if ((failures > 0)); then
  echo "${failures} check(s) failed" >&2
  exit 1
fi
echo "All dashboard assertions passed."
