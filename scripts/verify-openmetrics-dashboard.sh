#!/usr/bin/env bash
set -euo pipefail

# Asserts that the "Memgraph OpenMetrics" dashboard is the same in both charts
# and that every query in it is valid PromQL, so it works on Prometheus as well
# as VictoriaMetrics. promtool checks each query as a recording rule, with the
# Grafana variables replaced by values Prometheus accepts.

STANDALONE="charts/memgraph/dashboards/memgraph_openmetrics.json"
HA="charts/memgraph-high-availability/dashboards/memgraph_openmetrics.json"

failures=0

if cmp -s "$STANDALONE" "$HA"; then
  echo "ok       both charts ship the same dashboard"
else
  echo "NOT OK   ${STANDALONE} and ${HA} differ" >&2
  failures=$((failures + 1))
fi

rules="$(mktemp)"
trap 'rm -f "$rules"' EXIT
python3 - "$HA" >"$rules" <<'EOF'
import json, re, sys

def panels(ps):
    for p in ps:
        yield p
        yield from panels(p.get("panels", []))

print("groups:\n  - name: dashboard\n    rules:")
for p in panels(json.load(open(sys.argv[1]))["panels"]):
    for t in p.get("targets", []):
        expr = re.sub(r"\$__(rate_)?interval", "5m", t["expr"])
        expr = re.sub(r"\$\{?\w+\}?", ".*", expr)
        print(f"      - record: panel_{p['id']}_{t.get('refId', 'A')}\n        expr: {json.dumps(expr)}")
EOF

if docker run --rm -i --entrypoint sh prom/prometheus:v3.5.0 \
    -c 'cat >/tmp/rules.yml && promtool check rules /tmp/rules.yml' <"$rules" >/dev/null; then
  echo "ok       every query is valid PromQL"
else
  echo "NOT OK   some queries are not valid PromQL (see promtool output above)" >&2
  failures=$((failures + 1))
fi

if ((failures > 0)); then
  echo "${failures} check(s) failed" >&2
  exit 1
fi
echo "All OpenMetrics dashboard assertions passed."
