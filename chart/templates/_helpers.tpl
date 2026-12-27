{{/* code-server helpers. Deployed per-tenant by paas-operator as svc-{ref[:8]} into paas-ws-*. */}}
{{- define "code-server.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" -}}
{{- end -}}
{{- define "code-server.fullname" -}}
{{- if .Values.fullnameOverride -}}
{{- .Values.fullnameOverride | trunc 63 | trimSuffix "-" -}}
{{- else -}}
{{- $name := default .Chart.Name .Values.nameOverride -}}
{{- if contains $name .Release.Name -}}
{{- .Release.Name | trunc 63 | trimSuffix "-" -}}
{{- else -}}
{{- printf "%s-%s" .Release.Name $name | trunc 63 | trimSuffix "-" -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- define "code-server.chart" -}}
{{- printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" -}}
{{- end -}}
{{- define "code-server.selectorLabels" -}}
app.kubernetes.io/name: {{ include "code-server.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end -}}
{{- define "code-server.labels" -}}
helm.sh/chart: {{ include "code-server.chart" . }}
{{ include "code-server.selectorLabels" . }}
app.kubernetes.io/component: code-server
app.kubernetes.io/part-of: code-server
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- if .Chart.AppVersion }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
{{- end }}
{{- end -}}
{{- define "code-server.serviceAccountName" -}}
{{- if .Values.serviceAccount.create -}}
{{- default (include "code-server.fullname" .) .Values.serviceAccount.name -}}
{{- else -}}
{{- default "default" .Values.serviceAccount.name -}}
{{- end -}}
{{- end -}}
{{/* Secret carrying admin_password — auth.existingSecret wins. */}}
{{- define "code-server.secretName" -}}
{{- if .Values.auth.existingSecret -}}
{{- .Values.auth.existingSecret -}}
{{- else -}}
{{- printf "%s-secret" (include "code-server.fullname" .) -}}
{{- end -}}
{{- end -}}
{{/* explicit value wins; else the live Secret's value (stable across upgrades); else generate. */}}
{{- define "code-server.resolveSecretValue" -}}
{{- $ctx := .ctx -}}
{{- $val := .explicit -}}
{{- if not $val -}}
  {{- $live := lookup "v1" "Secret" $ctx.Release.Namespace (include "code-server.secretName" $ctx) -}}
  {{- if $live -}}
    {{- with $live.data -}}
      {{- with (index . $.key) -}}
        {{- $val = . | b64dec -}}
      {{- end -}}
    {{- end -}}
  {{- end -}}
{{- end -}}
{{- if not $val -}}
  {{- $val = randAlphaNum 24 -}}
{{- end -}}
{{- $val -}}
{{- end -}}

{{/*
{{/* PVC names — existingClaim wins. */}}
{{- define "code-server.workspacePvcName" -}}
{{- default (printf "%s-workspace" (include "code-server.fullname" .)) .Values.persistence.workspace.existingClaim -}}
{{- end -}}
{{- define "code-server.piDataPvcName" -}}
{{- default (printf "%s-pi-data" (include "code-server.fullname" .)) .Values.persistence.piData.existingClaim -}}
{{- end -}}

{{/*
Host of codeServer.publicUrl for --trusted-origins. code-server compares the
browser Origin's host (no scheme) against this list, so passing the full URL
would never match. Fails the render on a URL without a host.
*/}}
{{- define "code-server.trustedOriginHost" -}}
{{- $u := .Values.codeServer.publicUrl | toString -}}
{{- if $u -}}
{{- $h := (urlParse $u).host -}}
{{- if not $h -}}
{{- fail (printf "codeServer.publicUrl %q has no host (expected https://<host>)" $u) -}}
{{- end -}}
{{- $h -}}
{{- end -}}
{{- end -}}

{{/*
Parallel build jobs (MAKEFLAGS & co.): codeServer.buildJobs, else the
container's CPU limit rounded up ("2" → 2, "1500m" → 2), else 2. `nproc` in the
container reports the node's cores, not the limit (QA CS-10).
*/}}
{{- define "code-server.buildJobs" -}}
{{- $raw := .Values.codeServer.buildJobs -}}
{{- $j := ternary "" (toString $raw) (kindIs "invalid" $raw) -}}
{{- if eq $j "" -}}
{{- $cpu := toString (dig "limits" "cpu" "" (.Values.codeServer.resources | default dict)) -}}
{{- if hasSuffix "m" $cpu -}}
{{- $j = toString (int (ceil (divf (trimSuffix "m" $cpu | float64) 1000))) -}}
{{- else if $cpu -}}
{{- $j = toString (int (ceil ($cpu | float64))) -}}
{{- else -}}
{{- $j = "2" -}}
{{- end -}}
{{- end -}}
{{- if not (regexMatch "^[1-9][0-9]*$" $j) -}}
{{- fail (printf "codeServer.buildJobs %q must be a positive integer (derived from the CPU limit when empty)" $j) -}}
{{- end -}}
{{- $j -}}
{{- end -}}

{{/* HOME state on the pi-data volume (persistence.home.enabled, default true). */}}
{{- define "code-server.homeEnabled" -}}
{{- $h := (.Values.persistence | default dict).home | default dict -}}
{{- if ne (toString (ternary $h.enabled true (hasKey $h "enabled"))) "false" -}}true{{- end -}}
{{- end -}}

{{/* #1458: code-server's unix socket behind the cookie proxy. */}}
{{- define "code-server.socketPath" -}}/run/code-server/code-server.sock{{- end -}}

{{/* Only valid, non-default code-server levels can override its startup arguments. */}}
{{- define "code-server.logLevel" -}}
{{- $level := (.Values.codeServer | default dict).logLevel | default "" | toString | trim -}}
{{- if has $level (list "trace" "debug" "warn" "error") -}}{{ $level }}{{- end -}}
{{- end -}}

{{/*
0.1.15 one-shot maintenance requests (values maintenance.*, written by the platform
only). The value of maintenance.resetPiState as a string; "" when absent or empty
(an absent map = an older release's values; a map that is not a map is ignored too,
never a render failure). files/maintenance.sh validates the format; an empty value
renders nothing anywhere.
*/}}
{{- define "code-server.maintenance.resetPiState" -}}
{{- $m := .Values.maintenance -}}
{{- if kindIs "map" $m -}}{{- $m.resetPiState | default "" | toString | trim -}}{{- end -}}
{{- end -}}

{{/* What checksum/maintenance hashes: "<id>=<value>" of every non-empty request;
     "" = no request = no annotation. */}}
{{- define "code-server.maintenance.checksumInput" -}}
{{- with include "code-server.maintenance.resetPiState" . -}}resetPiState={{ . }}{{- end -}}
{{- end -}}
