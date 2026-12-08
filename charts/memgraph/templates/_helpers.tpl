{{/*
Expand the name of the chart.
*/}}
{{- define "memgraph.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Create a default fully qualified app name.
We truncate at 63 chars because some Kubernetes name fields are limited to this (by the DNS naming spec).
If release name contains chart name it will be used as a full name.
*/}}
{{- define "memgraph.fullname" -}}
{{- if .Values.fullnameOverride }}
{{- .Values.fullnameOverride | trunc 63 | trimSuffix "-" }}
{{- else }}
{{- $name := default .Chart.Name .Values.nameOverride }}
{{- if contains $name .Release.Name }}
{{- .Release.Name | trunc 63 | trimSuffix "-" }}
{{- else }}
{{- printf "%s-%s" .Release.Name $name | trunc 63 | trimSuffix "-" }}
{{- end }}
{{- end }}
{{- end }}

{{/*
Fully qualified name for the mg-exporter resources.
Prefixing with the release-scoped fullname allows multiple releases of this
chart to coexist in the same namespace without name collisions.
*/}}
{{- define "memgraph.exporter.fullname" -}}
{{- printf "%s-mg-exporter" (include "memgraph.fullname" .) | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Create chart name and version as used by the chart label.
*/}}
{{- define "memgraph.chart" -}}
{{- printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Common labels
*/}}
{{- define "memgraph.labels" -}}
helm.sh/chart: {{ include "memgraph.chart" . }}
{{ include "memgraph.selectorLabels" . }}
{{- if .Chart.AppVersion }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
{{- end }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end }}

{{/*
Selector labels
*/}}
{{- define "memgraph.selectorLabels" -}}
app.kubernetes.io/name: {{ include "memgraph.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end }}

{{/*
Create the name of the service account to use
*/}}
{{- define "memgraph.serviceAccountName" -}}
{{- if .Values.serviceAccount.create }}
{{- default (include "memgraph.fullname" .) .Values.serviceAccount.name }}
{{- else }}
{{- default "default" .Values.serviceAccount.name }}
{{- end }}
{{- end }}

{{- define "container.readinessProbe" -}}
readinessProbe:
{{- if .exec }}
  exec:
    command:
{{- range .exec.command }}
    - {{ . | quote }}
{{- end }}
{{- else }}
  tcpSocket:
    port: {{ .tcpSocket.port }}
{{- end }}
  failureThreshold: {{ .failureThreshold }}
  timeoutSeconds: {{ .timeoutSeconds }}
  periodSeconds: {{ .periodSeconds }}
  initialDelaySeconds: {{ .initialDelaySeconds }}
{{- end }}


{{- define "container.livenessProbe" -}}
livenessProbe:
{{- if .exec }}
  exec:
    command:
{{- range .exec.command }}
    - {{ . | quote }}
{{- end }}
{{- else }}
  tcpSocket:
    port: {{ .tcpSocket.port }}
{{- end }}
  failureThreshold: {{ .failureThreshold }}
  timeoutSeconds: {{ .timeoutSeconds }}
  periodSeconds: {{ .periodSeconds }}
  initialDelaySeconds: {{ .initialDelaySeconds }}
{{- end }}


{{- define "container.startupProbe" -}}
startupProbe:
{{- if .exec }}
  exec:
    command:
{{- range .exec.command }}
    - {{ . | quote }}
{{- end }}
{{- else }}
  tcpSocket:
    port: {{ .tcpSocket.port }}
{{- end }}
  failureThreshold: {{ .failureThreshold }}
  timeoutSeconds: {{ .timeoutSeconds }}
  periodSeconds: {{ .periodSeconds }}
  initialDelaySeconds: {{ .initialDelaySeconds }}
{{- end }}

{{- define "memgraph.vector.script" -}}
# Wait for Memgraph to open the log websocket (avoids "Connection refused" on startup)
max_wait_seconds=120
elapsed=0
until bash -c "exec 3<>/dev/tcp/127.0.0.1/{{ .Values.service.websocketPortMonitoring }}" >/dev/null 2>&1; do
  if [ "$elapsed" -ge "$max_wait_seconds" ]; then
    echo "Timed out waiting for Memgraph monitoring port {{ .Values.service.websocketPortMonitoring }} after ${max_wait_seconds}s" >&2
    exit 1
  fi
  sleep 2
  elapsed=$((elapsed + 2))
done
cat > /tmp/vector.yaml << VECEOF
data_dir: /tmp/vector-data

sources:
  memgraph_logs:
    type: websocket
    uri: "ws://127.0.0.1:{{ .Values.service.websocketPortMonitoring }}"

transforms:
  enrich:
    type: remap
    inputs: [memgraph_logs]
    source: |
      normalized_level = ""
      if exists(.message) && is_string(.message) {
        parsed, err = parse_json(.message)
        if err == null && is_object(parsed) {
          . = merge!(., parsed)
        }
      }
      if exists(.level) {
        normalized_level = downcase(to_string!(.level))
      } else if exists(.severity) {
        normalized_level = downcase(to_string!(.severity))
      }
      if normalized_level == "warning" {
        normalized_level = "warn"
      } else if normalized_level == "critical" {
        normalized_level = "fatal"
      }
      if normalized_level == "" {
        normalized_level = "unknown"
      }
      .level = normalized_level
      if !exists(._msg) {
        if exists(.message) {
          ._msg = to_string!(.message)
        } else if exists(.msg) {
          ._msg = to_string!(.msg)
        } else if exists(.log) {
          ._msg = to_string!(.log)
        } else {
          ._msg = encode_json(.)
        }
      }
      .message = ._msg
      .app = "memgraph"
      .job = "memgraph"
      .role = get_env_var!("ROLE")
      .namespace = get_env_var!("POD_NAMESPACE")
      .pod = get_env_var!("POD_NAME")
      .cluster_id = get_env_var!("CLUSTER_ID")
      .service_name = get_env_var!("SERVICE_NAME")
      .cluster_env = get_env_var!("CLUSTER_ENV")

sinks:
  logs:
    type: loki
    inputs: [enrich]
    endpoint: "{{ required "vectorRemote.logsEndpoint is required when vectorRemote is enabled" .Values.vectorRemote.logsEndpoint }}"
    healthcheck:
      enabled: false
{{- if .Values.vectorRemote.auth.secretName }}
    auth:
      strategy: basic
      user: "{{ "$" }}{{ "{MONITORING_USERNAME}" }}"
      password: "{{ "$" }}{{ "{MONITORING_PASSWORD}" }}"
{{- end }}
    encoding:
      codec: text
    labels:
      app: "{{ "{{ app }}" }}"
      job: "{{ "{{ job }}" }}"
      role: "{{ "{{ role }}" }}"
      namespace: "{{ "{{ namespace }}" }}"
      pod: "{{ "{{ pod }}" }}"
      level: "{{ "{{ level }}" }}"
      cluster_id: "{{ "{{ cluster_id }}" }}"
      service_name: "{{ "{{ service_name }}" }}"
      cluster_env: "{{ "{{ cluster_env }}" }}"
    remove_label_fields: true
VECEOF
mkdir -p /tmp/vector-data
exec vector -c /tmp/vector.yaml
{{- end }}

{{/*
A --memory-limit of 90% of the container memory limit, in MiB, so Memgraph refuses
queries before the kernel kills the container. Empty when the container has no memory
limit or the args already set --memory-limit. Takes a dict with "resources" and "args".
*/}}
{{- define "memgraph.memoryLimitArg" -}}
{{- $limit := get ((.resources | default dict).limits | default dict) "memory" -}}
{{- $userSets := false -}}
{{- range .args }}{{ if regexMatch "^--?memory[-_]limit(=|$)" (toString .) }}{{ $userSets = true }}{{ end }}{{ end -}}
{{- if and $limit (not $userSets) -}}
{{- $bytes := 0.0 -}}
{{- if kindIs "string" $limit -}}
{{- $number := regexFind "^[0-9]+(\\.[0-9]+)?" $limit -}}
{{- $unit := trimPrefix $number $limit -}}
{{- $factors := dict "" 1.0 "k" 1e3 "M" 1e6 "G" 1e9 "T" 1e12 "Ki" 1024.0 "Mi" 1048576.0 "Gi" 1073741824.0 "Ti" 1099511627776.0 -}}
{{- if or (not $number) (not (hasKey $factors $unit)) -}}
{{- fail (printf "Cannot read the container memory limit %q; set --memory-limit in memgraphConfig instead." $limit) -}}
{{- end -}}
{{- $bytes = mulf $number (get $factors $unit) -}}
{{- else -}}
{{- $bytes = float64 $limit -}}
{{- end -}}
- "--memory-limit={{ divf (mulf $bytes 0.9) 1048576 | floor | int64 }}"
{{- end -}}
{{- end }}
