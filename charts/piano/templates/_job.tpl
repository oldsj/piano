{{/*
Every job's pod, NetworkPolicy and database peer come from here, so a new job cannot miss one:
its pods carry app.jobLabels, the database's NetworkPolicy admits every name in app.jobs, and
the job's own NetworkPolicy allows DNS and the database and nothing else.
*/}}

{{/* Pod labels for one job: app.kubernetes.io/name <chart>-<job>. A different name from the
server's pods, so its Service, NetworkPolicy and PodDisruptionBudget never select a job. */}}
{{- define "app.jobLabels" -}}
{{- $root := index . 0 -}}
app.kubernetes.io/name: {{ printf "%s-%s" $root.Chart.Name (index . 1) }}
app.kubernetes.io/instance: {{ $root.Release.Name | quote }}
{{- end -}}

{{/* The jobs whose pods connect to the database, besides the server: migrate, which always
runs, and every job that is turned on. The database's NetworkPolicy admits exactly these. Add a
new job's name here when its values say enabled. */}}
{{- define "app.jobs" -}}
{{- $jobs := list "migrate" -}}
{{- if .Values.backup.enabled -}}
{{- $jobs = append $jobs "backup" -}}
{{- end -}}
{{- toJson $jobs -}}
{{- end -}}

{{/*
The TLS variables for any database connection, when there is a CA: pgx reads these libpq
variables, so the server's certificate and name are checked.
*/}}
{{- define "app.databaseTLSEnv" -}}
{{- if include "app.dbCASecret" . }}
- name: PGSSLMODE
  value: verify-full
- name: PGSSLROOTCERT
  value: /etc/db-ca/ca.crt
{{- end }}
{{- end -}}

{{/*
One database role's connection, as the variable named by "env". With CNPG the user and password
come from the role's basic-auth Secret, which the cluster also reads to set the role's password;
without it, from a Secret holding a URL.
Usage: include "app.roleDatabaseEnv" (dict "root" $ "role" "reader" "env" "READER_DATABASE_URL")
*/}}
{{- define "app.roleDatabaseEnv" -}}
{{- $root := .root -}}
{{- $r := index $root.Values.database.roles .role -}}
{{- $prefix := upper .role -}}
{{- if $root.Values.database.cnpg.enabled }}
{{- $secret := required (printf "database.roles.%s.roleSecret is required with database.cnpg.enabled: a kubernetes.io/basic-auth Secret (username: %s)" .role .role) $r.roleSecret }}
- name: {{ $prefix }}_DB_USER
  valueFrom:
    secretKeyRef:
      name: {{ $secret | quote }}
      key: username
- name: {{ $prefix }}_DB_PASSWORD
  valueFrom:
    secretKeyRef:
      name: {{ $secret | quote }}
      key: password
# A keyword DSN, so the password needs no URL escaping. Kubernetes fills in the two $(...).
- name: {{ .env }}
  value: {{ printf "host=%s-rw port=5432 dbname=app user=$(%s_DB_USER) password='$(%s_DB_PASSWORD)'" (include "app.dbCluster" $root) $prefix $prefix | quote }}
{{- else }}
- name: {{ .env }}
  valueFrom:
    secretKeyRef:
      name: {{ required (printf "database.roles.%s.existingSecret is required without database.cnpg.enabled: a Secret holding a URL for role %s" .role .role) $r.existingSecret | quote }}
      key: {{ $r.urlKey | quote }}
{{- end }}
{{- end -}}

{{/*
A job's pod template (metadata and spec): restricted like the server's pod, never restarted in
place. "env" is the job's environment as YAML list items (its database connection first);
"volumeMounts" and "volumes" are optional YAML list items for what the job writes to.
Usage: include "app.jobPod" (dict "root" $ "name" "migrate" "args" (list "migrate") "env" $env "resources" $r)
*/}}
{{- define "app.jobPod" -}}
{{- $root := .root -}}
{{- $ca := include "app.dbCASecret" $root -}}
metadata:
  labels:
    {{- include "app.jobLabels" (list $root .name) | nindent 4 }}
spec:
  automountServiceAccountToken: false
  enableServiceLinks: false
  restartPolicy: Never
  securityContext:
    runAsNonRoot: true
    runAsUser: 65532
    runAsGroup: 65532
    {{- if .volumes }}
    # So the job can write to its volume.
    fsGroup: 65532
    {{- end }}
    seccompProfile:
      type: RuntimeDefault
  containers:
    - name: {{ .name }}
      image: {{ printf "%s@%s" $root.Values.image.repository (required "image.digest is required" $root.Values.image.digest) | quote }}
      imagePullPolicy: IfNotPresent
      args:
        {{- toYaml .args | nindent 8 }}
      env:
        - name: LOG_LEVEL
          value: {{ $root.Values.config.logLevel | quote }}
        {{- .env | nindent 8 }}
        {{- include "app.databaseTLSEnv" $root | nindent 8 }}
      securityContext:
        privileged: false
        allowPrivilegeEscalation: false
        readOnlyRootFilesystem: true
        capabilities:
          drop: [ALL]
      resources:
        {{- toYaml .resources | nindent 8 }}
      {{- if or $ca .volumeMounts }}
      volumeMounts:
        {{- if $ca }}
        - name: db-ca
          mountPath: /etc/db-ca
          readOnly: true
        {{- end }}
        {{- with .volumeMounts }}
        {{- . | nindent 8 }}
        {{- end }}
      {{- end }}
  {{- if or $ca .volumes }}
  volumes:
    {{- if $ca }}
    - name: db-ca
      secret:
        secretName: {{ $ca | quote }}
        defaultMode: 0444
        items:
          - key: ca.crt
            path: ca.crt
    {{- end }}
    {{- with .volumes }}
    {{- . | nindent 4 }}
    {{- end }}
  {{- end }}
{{- end -}}

{{/*
A job's NetworkPolicy: no connections in; out only to DNS and the database.
Usage: include "app.jobNetworkPolicy" (dict "root" $ "name" "migrate" "annotations" (dict ...))
*/}}
{{- define "app.jobNetworkPolicy" -}}
{{- $root := .root -}}
{{- $np := $root.Values.networkPolicy -}}
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: {{ printf "%s-%s" (include "app.fullname" $root) .name }}
  labels:
    {{- include "app.labels" $root | nindent 4 }}
  {{- with .annotations }}
  annotations:
    {{- toYaml . | nindent 4 }}
  {{- end }}
spec:
  podSelector:
    matchLabels:
      {{- include "app.jobLabels" (list $root .name) | nindent 6 }}
  policyTypes: [Ingress, Egress]
  ingress: []
  egress:
    {{- with $np.dnsTo }}
    - to:
        {{- toYaml . | nindent 8 }}
      ports:
        - port: 53
          protocol: UDP
        - port: 53
          protocol: TCP
    {{- end }}
    {{- if $root.Values.database.cnpg.enabled }}
    - to:
        - podSelector:
            matchLabels:
              cnpg.io/cluster: {{ include "app.dbCluster" $root }}
      ports:
        - port: 5432
          protocol: TCP
    {{- end }}
    {{- with $np.databaseTo }}
    - to:
        {{- toYaml . | nindent 8 }}
      ports:
        - port: {{ $np.databasePort }}
          protocol: TCP
    {{- end }}
{{- end -}}
