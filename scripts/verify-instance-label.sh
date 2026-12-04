#!/usr/bin/env bash
set -euo pipefail

# Asserts that every direct scrape of Memgraph labels its series with
# instance=<pod name>, the label the Memgraph Grafana dashboards and alerts
# group and filter by. Without it, instance is the scraped address.

STANDALONE="charts/memgraph"
HA="charts/memgraph-high-availability"
DIRECT=(--set scrapeMemgraphDirectly=true)
SERVICE_MONITOR=(--set prometheus.serviceMonitor.enabled=true)
VMAGENT=(--set vmagentRemote.enabled=true --set vmagentRemote.remoteWrite.url=http://vm:8428/api/v1/write)

failures=0

render() {
  local chart="$1"
  shift
  helm template test "$chart" "${DIRECT[@]}" "$@"
}

count() {
  local pattern="$1" rendered="$2"
  grep -c -E -- "$pattern" <<<"$rendered" || true
}

check() {
  local desc="$1" expected="$2" actual="$3"
  if [[ "$actual" == "$expected" ]]; then
    echo "ok       ${desc} (${actual})"
  else
    echo "NOT OK   ${desc}: expected ${expected}, got ${actual}" >&2
    failures=$((failures + 1))
  fi
}

POD_NAME_RELABEL='sourceLabels: \[__meta_kubernetes_pod_name\]'

for chart in "$STANDALONE" "$HA"; do
  rendered="$(render "$chart" "${SERVICE_MONITOR[@]}")"
  check "${chart} ServiceMonitor relabels instance from the pod name" 1 \
    "$(count "$POD_NAME_RELABEL" "$rendered")"
  check "${chart} ServiceMonitor targets the instance label" 1 \
    "$(count '^[[:space:]]*targetLabel: instance$' "$rendered")"
done

rendered="$(render "$STANDALONE" "${VMAGENT[@]}")"
check "standalone vmagent labels the pod" 1 \
  "$(count '^[[:space:]]*instance: test-memgraph-0$' "$rendered")"

# Three coordinators plus two data instances.
rendered="$(render "$HA" "${VMAGENT[@]}")"
check "HA vmagent labels each coordinator pod" 3 \
  "$(count '^[[:space:]]*instance: memgraph-coordinator-[1-3]-0$' "$rendered")"
check "HA vmagent labels each data pod" 2 \
  "$(count '^[[:space:]]*instance: memgraph-data-[01]-0$' "$rendered")"

if ((failures > 0)); then
  echo "${failures} check(s) failed" >&2
  exit 1
fi
