{{- define "awi.azureName" -}}
{{- default (printf "id-%s" .Values.identity.name) .Values.identity.azureName -}}
{{- end -}}
{{- define "awi.configMap" -}}
{{- default (printf "%s-identity" .Values.identity.name) .Values.identity.configMapName -}}
{{- end -}}
{{- define "awi.rgId" -}}
/subscriptions/{{ .root.Values.azure.subscriptionId }}/resourceGroups/{{ .rg }}
{{- end -}}
