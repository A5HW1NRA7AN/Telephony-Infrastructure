{{- define "telephony.image" -}}
{{- $image := required "An application image pinned by digest is required" . -}}
{{- if not (regexMatch "^[^[:space:]@]+@sha256:[a-f0-9]{64}$" $image) -}}
{{- fail "Application images must be pinned by sha256 digest" -}}
{{- end -}}
{{- $image -}}
{{- end -}}

{{- define "telephony.secret" -}}
valueFrom:
  secretKeyRef:
    name: {{ .name | quote }}
    key: {{ .key }}
{{- end -}}
