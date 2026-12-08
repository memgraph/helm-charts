#!/usr/bin/env bash
set -euo pipefail

# Asserts which Memgraph alert rules each chart provisions, and that every rule
# reads only this release's series: each memgraph_* selector carries the
# release's cluster label, so two releases in one Prometheus don't alert twice.

STANDALONE="charts/memgraph"
HA="charts/memgraph-high-availability"
ENABLED=(--set prometheus.prometheusRule.enabled=true --set prometheus.serviceMonitor.enabled=true)
DIRECT=(--set scrapeMemgraphDirectly=true)

failures=0

# A chart that provisions no rules has no template for --show-only to find.
render() {
  local chart="$1" out err
  shift
  err="$(mktemp)"
  if out="$(helm template test "$chart" "$@" --show-only templates/prometheusrule-memgraph.yaml 2>"$err")"; then
    echo "$out"
  elif ! grep -q "could not find template" "$err"; then
    cat "$err" >&2
    rm -f "$err"
    return 1
  fi
  rm -f "$err"
}

count() {
  local pattern="$1" rendered="$2"
  grep -c -E -- "$pattern" <<<"$rendered" || true
}

# memgraph_* names not followed by the cluster selector.
unscoped() {
  local cluster="$1" rendered="$2"
  { grep -oE 'memgraph_[a-zA-Z0-9_]+(\{[^}]*)?' <<<"$rendered" || true; } \
    | { grep -vE "^memgraph_[a-zA-Z0-9_]+\\{cluster=\"${cluster}\"" || true; } | wc -l | tr -d ' '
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

for chart in "$STANDALONE" "$HA"; do
  helm template test "$chart" >/dev/null
  rendered="$(render "$chart" "${DIRECT[@]}")"
  check "${chart} provisions no rules unless enabled" 0 "$(count '^kind: PrometheusRule$' "$rendered")"
  rendered="$(render "$chart" "${ENABLED[@]}")"
  check "${chart} provisions no rules through the exporter" 0 "$(count '^kind: PrometheusRule$' "$rendered")"

  rendered="$(render "$chart" "${ENABLED[@]}" "${DIRECT[@]}")"
  check "${chart} rules carry the kube-prometheus-stack release label" 1 \
    "$(count '^    release: kube-prometheus-stack$' "$rendered")"
  check "${chart} every memgraph_* selector is scoped to the release" 0 "$(unscoped test "$rendered")"
  check "${chart} every rule carries the cluster label" "$(count '^ *- alert:' "$rendered")" \
    "$(count 'labels: \{cluster: "test", severity:' "$rendered")"
  check "${chart} snapshots go stale after 6 hours by default" 1 "$(count '> 6 \* 3600' "$rendered")"

  rendered="$(render "$chart" "${ENABLED[@]}" "${DIRECT[@]}" --set prometheus.cluster=prod \
    --set prometheus.prometheusRule.snapshotStaleHours=12)"
  check "${chart} rules follow prometheus.cluster" 0 "$(unscoped prod "$rendered")"
  check "${chart} every rule's cluster label follows prometheus.cluster" "$(count '^ *- alert:' "$rendered")" \
    "$(count 'labels: \{cluster: "prod", severity:' "$rendered")"
  check "${chart} snapshots go stale after snapshotStaleHours" 1 "$(count '> 12 \* 3600' "$rendered")"

  for zero in 0 '"0"'; do
    rendered="$(render "$chart" "${ENABLED[@]}" "${DIRECT[@]}" --set-json "prometheus.prometheusRule.snapshotStaleHours=${zero}")"
    check "${chart} snapshotStaleHours ${zero} uses the default" 1 "$(count '> 6 \* 3600' "$rendered")"
  done
done

for chart in "$STANDALONE" "$HA"; do
  rendered="$(render "$chart" "${ENABLED[@]}" "${DIRECT[@]}" --set prometheus.cluster=2024)"
  check "${chart} rules read a numeric prometheus.cluster as a string" 0 "$(unscoped 2024 "$rendered")"
  for bad in 'prometheus.cluster=prod #1' 'prometheus.prometheusRule.snapshotStaleHours=6h'; do
    check "${chart} refuses ${bad}" failed \
      "$(helm template test "$chart" "${ENABLED[@]}" "${DIRECT[@]}" --set-string "$bad" >/dev/null 2>&1 && echo rendered || echo failed)"
  done
  check "${chart} refuses rules without a scrape that adds the cluster label" failed \
    "$(helm template test "$chart" "${ENABLED[@]}" "${DIRECT[@]}" --set prometheus.serviceMonitor.enabled=false >/dev/null 2>&1 && echo rendered || echo failed)"
  rendered="$(render "$chart" "${ENABLED[@]}" "${DIRECT[@]}" --set prometheus.serviceMonitor.enabled=false \
    --set vmagentRemote.enabled=true --set vmagentRemote.remoteWrite.url=http://vm:8428/api/v1/write)"
  check "${chart} provisions rules with vmagentRemote instead" 1 "$(count '^kind: PrometheusRule$' "$rendered")"
  check "${chart} renders after --reuse-values from a release without prometheusRule" rendered \
    "$(helm template test "$chart" "${DIRECT[@]}" --set prometheus.prometheusRule=null >/dev/null && echo rendered || echo failed)"
done

# An upgrade with --reuse-values keeps the earlier release's values, which have no
# prometheusRule block beyond enabled; the rules must still render valid PromQL.
for chart in "$STANDALONE" "$HA"; do
  rendered="$(helm template test "$chart" "${DIRECT[@]}" --set prometheus.prometheusRule.snapshotStaleHours=null \
    --set prometheus.prometheusRule.enabled=true --set prometheus.serviceMonitor.enabled=true --show-only templates/prometheusrule-memgraph.yaml || true)"
  check "${chart} snapshots go stale after 6 hours without snapshotStaleHours" 1 "$(count '> 6 \* 3600' "$rendered")"
done

check "HA provisions all 29 rules" 29 \
  "$(count '^ *- alert: Memgraph' "$(render "$HA" "${ENABLED[@]}" "${DIRECT[@]}")")"
check "standalone provisions the 15 single-instance rules" 15 \
  "$(count '^ *- alert: Memgraph' "$(render "$STANDALONE" "${ENABLED[@]}" "${DIRECT[@]}")")"
check "standalone provisions no HA or replication rules" 0 \
  "$(count 'alert: Memgraph(WriteableMains|Failover|Replica|SyncReplica|StrictSync|NoRaft|Coordinator|RaftTerm|MixedVersions)' \
    "$(render "$STANDALONE" "${ENABLED[@]}" "${DIRECT[@]}")")"

# The standalone rules are copies of HA rules, which the unit tests cover.
check "every standalone rule is an HA rule" 0 "$(python3 - "$STANDALONE/alerts/memgraph-alerts.yml" "$HA/alerts/memgraph-alerts.yml" <<'PY'
import re, sys
standalone, ha = (open(path).read() for path in sys.argv[1:])
print(sum(rule not in ha for rule in re.findall(r"^ +- alert:.*\n(?:^ {8}.*\n)*", standalone, re.M)))
PY
)"
for alert in $(grep -oE 'alert: Memgraph[A-Za-z]+' "$HA/alerts/memgraph-alerts.yml" | cut -d' ' -f2 | sort -u); do
  grep -q "alertname: ${alert}$" scripts/memgraph-alerts-test.yml || check "${alert} has a unit test" yes no
done

# Unit tests: every rule fires on the series it watches, and only for its own
# release. promtool runs in the Prometheus image, so it needs Docker.
tests="$(mktemp -d)"
trap 'rm -rf "$tests"' EXIT
render "$HA" "${ENABLED[@]}" "${DIRECT[@]}" | sed -n '/^spec:/,$p' | tail -n +2 | sed 's/^  //' >"$tests/rules.yml"
render "$STANDALONE" "${ENABLED[@]}" "${DIRECT[@]}" | sed -n '/^spec:/,$p' | tail -n +2 | sed 's/^  //' >"$tests/standalone.yml"
cp scripts/memgraph-alerts-test.yml "$tests/test.yml"
if tar -C "$tests" -c . | docker run --rm -i --entrypoint sh prom/prometheus:v3.5.0 \
    -c 'mkdir /tmp/t && tar -x -C /tmp/t && promtool check rules /tmp/t/standalone.yml && promtool test rules /tmp/t/test.yml'; then
  echo "ok       promtool unit tests"
else
  echo "NOT OK   promtool unit tests" >&2
  failures=$((failures + 1))
fi

if ((failures > 0)); then
  echo "${failures} check(s) failed" >&2
  exit 1
fi
echo "All alert-rule assertions passed."
