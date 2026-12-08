#!/usr/bin/env bash
set -euo pipefail

# Asserts that every direct scrape of Memgraph labels its series with
# instance=<pod name> and cluster=<deployment>, so series from different
# deployments do not mix. Without them, instance is the scraped address.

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
  check "${chart} ServiceMonitor targets the cluster label" 1 \
    "$(count '^[[:space:]]*- targetLabel: cluster$' "$rendered")"
done

for chart in "$STANDALONE" "$HA"; do
  rendered="$(render "$chart" "${SERVICE_MONITOR[@]}")"
  check "${chart} ServiceMonitor sets cluster to the release name" 1 \
    "$(count '^[[:space:]]*replacement: "test"$' "$rendered")"
  rendered="$(render "$chart" "${SERVICE_MONITOR[@]}" --set prometheus.cluster=prod)"
  check "${chart} ServiceMonitor sets cluster to prometheus.cluster" 1 \
    "$(count '^[[:space:]]*replacement: "prod"$' "$rendered")"
  rendered="$(render "$chart" "${SERVICE_MONITOR[@]}" --set-string prometheus.cluster=2024)"
  check "${chart} ServiceMonitor keeps a numeric cluster a string" 1 \
    "$(count '^[[:space:]]*replacement: "2024"$' "$rendered")"
done

rendered="$(render "$STANDALONE" "${VMAGENT[@]}")"
check "standalone vmagent sets cluster to the release name" 1 \
  "$(count '^[[:space:]]*cluster: "test"$' "$rendered")"
check "standalone vmagent labels the pod" 1 \
  "$(count '^[[:space:]]*instance: test-memgraph-0$' "$rendered")"
check "standalone vmagent sets the namespace" 1 \
  "$(count '^[[:space:]]*namespace: "default"$' "$rendered")"
check "standalone vmagent sets pod to the pod name" 1 \
  "$(count '^[[:space:]]*pod: test-memgraph-0$' "$rendered")"
rendered="$(render "$STANDALONE" "${VMAGENT[@]}" --set replicaCount=2)"
check "standalone vmagent names no pod when the Service balances several replicas" 0 \
  "$(count '^[[:space:]]*(instance|pod): ' "$rendered")"

for chart in "$STANDALONE" "$HA"; do
  rendered="$(render "$chart" "${VMAGENT[@]}")"
  check "${chart} vmagent's Memgraph job sets honor_labels" 1 \
    "$(count '^[[:space:]]*honor_labels: true$' "$rendered")"
  check "${chart} vmagent reloads its scrape config" 1 \
    "$(count '^[[:space:]]*- -promscrape.configCheckInterval=30s$' "$rendered")"
  rendered="$(render "$chart" "${VMAGENT[@]}" --set-string prometheus.cluster=2024)"
  expected=1
  [[ "$chart" == "$HA" ]] && expected=5
  check "${chart} vmagent sets cluster to prometheus.cluster as a string" "$expected" \
    "$(count '^[[:space:]]*cluster: "2024"$' "$rendered")"
done

# Three coordinators plus two data instances.
rendered="$(render "$HA" "${VMAGENT[@]}")"
check "HA vmagent sets cluster on every target" 5 \
  "$(count '^[[:space:]]*cluster: "test"$' "$rendered")"
check "HA vmagent labels each coordinator pod" 3 \
  "$(count '^[[:space:]]*instance: memgraph-coordinator-[1-3]-0$' "$rendered")"
check "HA vmagent labels each data pod" 2 \
  "$(count '^[[:space:]]*instance: memgraph-data-[01]-0$' "$rendered")"
check "HA vmagent sets namespace on every target" 5 \
  "$(count '^[[:space:]]*namespace: "default"$' "$rendered")"
check "HA vmagent sets pod to the pod name on every target" 5 \
  "$(count '^[[:space:]]*pod: memgraph-(coordinator-[1-3]|data-[01])-0$' "$rendered")"

if ((failures > 0)); then
  echo "${failures} check(s) failed" >&2
  exit 1
fi
echo "All instance-label assertions passed."
