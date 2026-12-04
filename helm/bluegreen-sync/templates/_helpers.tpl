{{/*
基础名称与标签
*/}}
{{- define "bluegreen-sync.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" }}
{{- end }}

{{- define "bluegreen-sync.fullname" -}}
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

{{- define "bluegreen-sync.labels" -}}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" }}
app.kubernetes.io/name: {{ include "bluegreen-sync.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
app.kubernetes.io/component: api
{{- end }}

{{- define "bluegreen-sync.selectorLabels" -}}
app.kubernetes.io/name: {{ include "bluegreen-sync.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end }}

{{- define "bluegreen-sync.serviceAccountName" -}}
{{- if .Values.serviceAccount.create }}
{{- default (include "bluegreen-sync.fullname" .) .Values.serviceAccount.name }}
{{- else }}
{{- default "default" .Values.serviceAccount.name }}
{{- end }}
{{- end }}

{{- define "bluegreen-sync.secretName" -}}
{{- if .Values.secrets.existingSecret }}
{{- .Values.secrets.existingSecret }}
{{- else }}
{{- include "bluegreen-sync.fullname" . }}
{{- end }}
{{- end }}

{{- define "bluegreen-sync.image" -}}
{{- printf "%s:%s" .Values.image.repository (default .Chart.AppVersion .Values.image.tag) }}
{{- end }}

{{/*
密码来源：
1) Secret Manager CSI 挂载为 configtree，Spring 直接读取 bluegreen.pg.password / bluegreen.ch.password
2) 已有/新建 Kubernetes Secret，通过环境变量注入
*/}}
{{- define "bluegreen-sync.secretEnv" -}}
{{- if .Values.secretManager.enabled }}
- name: SPRING_CONFIG_IMPORT
  value: "optional:configtree:/mnt/secrets"
{{- else if or .Values.secrets.create .Values.secrets.existingSecret }}
- name: PG_PASSWORD
  valueFrom:
    secretKeyRef:
      name: {{ include "bluegreen-sync.secretName" . }}
      key: {{ .Values.secrets.pgPasswordKey }}
- name: CH_PASSWORD
  valueFrom:
    secretKeyRef:
      name: {{ include "bluegreen-sync.secretName" . }}
      key: {{ .Values.secrets.chPasswordKey }}
- name: SS_PASSWORD
  valueFrom:
    secretKeyRef:
      name: {{ include "bluegreen-sync.secretName" . }}
      key: {{ .Values.secrets.ssPasswordKey }}
{{- end }}
{{- end }}
