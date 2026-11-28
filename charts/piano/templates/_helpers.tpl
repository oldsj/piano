{{- define "app.fullname" -}}
{{- default .Release.Name .Values.fullnameOverride | trunc 50 | trimSuffix "-" -}}
{{- end -}}

{{- define "app.selectorLabels" -}}
app.kubernetes.io/name: {{ .Chart.Name }}
app.kubernetes.io/instance: {{ .Release.Name | quote }}
{{- end -}}

{{- define "app.labels" -}}
{{ include "app.selectorLabels" . }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
app.kubernetes.io/managed-by: {{ .Release.Service | quote }}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | quote }}
{{- end -}}

{{- define "app.dbCluster" -}}
{{- printf "%s-db" (include "app.fullname" .) -}}
{{- end -}}

{{- define "app.dbSecret" -}}
{{- if .Values.database.cnpg.enabled -}}
{{- printf "%s-app" (include "app.dbCluster" .) -}}
{{- else -}}
{{- required "database.existingSecret is required when database.cnpg.enabled is false" .Values.database.existingSecret -}}
{{- end -}}
{{- end -}}

{{- define "app.dbCASecret" -}}
{{- if .Values.database.cnpg.enabled -}}
{{- printf "%s-ca" (include "app.dbCluster" .) -}}
{{- else -}}
{{- .Values.database.caSecret -}}
{{- end -}}
{{- end -}}

{{- define "app.secretName" -}}
{{- .Values.secrets.existingSecret -}}
{{- end -}}


{{- /* The Host names the app answers to: its Service's names, the route's and config.allowedHosts. */ -}}
{{- define "app.allowedHosts" -}}
{{- $name := include "app.fullname" . -}}
{{- $hosts := list $name (printf "%s.%s" $name .Release.Namespace) (printf "%s.%s.svc" $name .Release.Namespace) (printf "%s.%s.svc.cluster.local" $name .Release.Namespace) -}}
{{- if and .Values.route.enabled .Values.route.hostname -}}
{{- $hosts = append $hosts .Values.route.hostname -}}
{{- end -}}
{{- join "," (concat $hosts .Values.config.allowedHosts | uniq) -}}
{{- end -}}

{{- /* Fails the render on an auth setup that is missing or unsafe. Included by the Deployment. */ -}}
{{- define "app.checkAuth" -}}
{{- $auth := .Values.auth -}}
{{- if not (has $auth.mode (list "oidc" "proxy" "none")) -}}
{{- fail "auth.mode is required: oidc, proxy or none (there is no default)" -}}
{{- end -}}
{{- if eq $auth.mode "oidc" -}}
{{- $oidc := $auth.oidc | default dict -}}
{{- if not (and $oidc.clientID $oidc.existingSecret) -}}
{{- fail "auth.mode oidc needs auth.oidc.clientID and auth.oidc.existingSecret" -}}
{{- end -}}
{{- if not (or $auth.allowedSubjects $oidc.allowedEmailsKey) -}}
{{- fail "auth.mode oidc needs auth.allowedSubjects or auth.oidc.allowedEmailsKey: somebody must be allowed in" -}}
{{- end -}}
{{- if and .Values.networkPolicy.enabled (not (and $oidc.to $oidc.ports)) -}}
{{- fail "auth.mode oidc needs auth.oidc.to and auth.oidc.ports: the provider's NetworkPolicy peers and TCP ports" -}}
{{- end -}}
{{- end -}}
{{- if eq $auth.mode "proxy" -}}
{{- if not (and $auth.proxy.header $auth.proxy.cidrs) -}}
{{- fail "auth.mode proxy needs auth.proxy.header and auth.proxy.cidrs (the proxy's addresses)" -}}
{{- end -}}
{{- if not (and .Values.networkPolicy.enabled .Values.networkPolicy.ingressFrom) -}}
{{- fail "auth.mode proxy needs networkPolicy.enabled and networkPolicy.ingressFrom naming the proxy's pods: without it any pod could name a user" -}}
{{- end -}}
{{- end -}}
{{- end -}}
