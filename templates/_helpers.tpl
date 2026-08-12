{{- define "kafka-kraft.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{- define "kafka-kraft.fullname" -}}
{{- $raw := ternary .Values.fullnameOverride (printf "%s-%s" .Release.Name (include "kafka-kraft.name" .)) (ne .Values.fullnameOverride "") -}}
{{- if gt (len $raw) 40 -}}
{{- printf "%s-%s" ($raw | trunc 32 | trimSuffix "-") ($raw | sha256sum | trunc 7) -}}
{{- else -}}{{- $raw | trimSuffix "-" -}}{{- end -}}
{{- end -}}

{{- define "kafka-kraft.boundedName" -}}
{{- $raw := . -}}
{{- if gt (len $raw) 63 -}}
{{- printf "%s-%s" ($raw | trunc 55 | trimSuffix "-") ($raw | sha256sum | trunc 7) -}}
{{- else -}}{{- $raw | trimSuffix "-" -}}{{- end -}}
{{- end -}}

{{- define "kafka-kraft.labels" -}}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" }}
app.kubernetes.io/name: {{ include "kafka-kraft.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- with .Values.commonLabels }}
{{ toYaml . }}
{{- end }}
{{- end -}}

{{- define "kafka-kraft.selectorLabels" -}}
app.kubernetes.io/name: {{ include "kafka-kraft.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end -}}

{{- define "kafka-kraft.image" -}}
{{- if .Values.image.digest -}}
{{ printf "%s/%s@%s" .Values.image.registry .Values.image.repository .Values.image.digest }}
{{- else -}}
{{ printf "%s/%s:%s" .Values.image.registry .Values.image.repository .Values.image.tag }}
{{- end -}}
{{- end -}}

{{- define "kafka-kraft.managementUiImage" -}}
{{- if .Values.managementUi.image.digest -}}
{{ printf "%s/%s@%s" .Values.managementUi.image.registry .Values.managementUi.image.repository .Values.managementUi.image.digest }}
{{- else -}}
{{ printf "%s/%s:%s" .Values.managementUi.image.registry .Values.managementUi.image.repository .Values.managementUi.image.tag }}
{{- end -}}
{{- end -}}

{{- define "kafka-kraft.managementUiName" -}}
{{- include "kafka-kraft.boundedName" (printf "%s-ui-%s" (include "kafka-kraft.fullname" .root) .instance.name) -}}
{{- end -}}

{{- define "kafka-kraft.managementUiKafkaSecret" -}}
{{- if .instance.kafkaClientSecretName -}}
{{- .instance.kafkaClientSecretName -}}
{{- else -}}
{{- include "kafka-kraft.selfSignedClientSecretName" (dict "root" .root "name" .instance.kafkaPrincipal "secretName" "") -}}
{{- end -}}
{{- end -}}

{{- define "kafka-kraft.managementUiWebLoginSecret" -}}
{{- if .instance.webLoginSecret.name -}}
{{- .instance.webLoginSecret.name -}}
{{- else -}}
{{- include "kafka-kraft.boundedName" (printf "%s-ui-%s-web-login" (include "kafka-kraft.fullname" .root) .instance.name) -}}
{{- end -}}
{{- end -}}

{{- define "kafka-kraft.serviceAccountName" -}}
{{- if .Values.serviceAccount.create -}}
{{- default (include "kafka-kraft.fullname" .) .Values.serviceAccount.name -}}
{{- else -}}
{{- required "serviceAccount.name is required when serviceAccount.create=false" .Values.serviceAccount.name -}}
{{- end -}}
{{- end -}}

{{- define "kafka-kraft.volumePermissionsServiceAccountName" -}}
{{- if .Values.volumePermissions.serviceAccount.create -}}
{{- default (printf "%s-volume-permissions" (include "kafka-kraft.fullname" .)) .Values.volumePermissions.serviceAccount.name -}}
{{- else -}}
{{- required "volumePermissions.serviceAccount.name is required when serviceAccount.create=false" .Values.volumePermissions.serviceAccount.name -}}
{{- end -}}
{{- end -}}

{{- define "kafka-kraft.controllerHeadless" -}}{{ include "kafka-kraft.fullname" . }}-controller-headless{{- end -}}
{{- define "kafka-kraft.brokerHeadless" -}}{{ include "kafka-kraft.fullname" . }}-broker-headless{{- end -}}
{{- define "kafka-kraft.bootstrapService" -}}{{ include "kafka-kraft.fullname" . }}-bootstrap{{- end -}}

{{- define "kafka-kraft.controllerTlsSecret" -}}
{{- if eq .Values.tls.provider "certManager" -}}
{{- default (printf "%s-controller-tls" (include "kafka-kraft.fullname" .)) .Values.tls.certManager.controllerSecretName -}}
{{- else if eq .Values.tls.provider "helmSelfSigned" -}}
{{- default (printf "%s-selfsigned-tls" (include "kafka-kraft.fullname" .)) .Values.tls.helmSelfSigned.secretName -}}
{{- else -}}
{{- .Values.tls.existingSecret.controllerSecretName -}}
{{- end -}}
{{- end -}}

{{- define "kafka-kraft.brokerTlsSecret" -}}
{{- if eq .Values.tls.provider "certManager" -}}
{{- default (printf "%s-broker-tls" (include "kafka-kraft.fullname" .)) .Values.tls.certManager.brokerSecretName -}}
{{- else if eq .Values.tls.provider "helmSelfSigned" -}}
{{- default (printf "%s-selfsigned-tls" (include "kafka-kraft.fullname" .)) .Values.tls.helmSelfSigned.secretName -}}
{{- else -}}
{{- .Values.tls.existingSecret.brokerSecretName -}}
{{- end -}}
{{- end -}}

{{- define "kafka-kraft.tlsPasswordSecret" -}}
{{- if eq .Values.tls.provider "helmSelfSigned" -}}
{{- include "kafka-kraft.controllerTlsSecret" . -}}
{{- else -}}{{- .Values.tls.passwordSecret.name -}}{{- end -}}
{{- end -}}

{{- define "kafka-kraft.tlsBootstrapServiceAccountName" -}}
{{- if .Values.tls.helmSelfSigned.serviceAccount.create -}}
{{- default (printf "%s-tls-bootstrap" (include "kafka-kraft.fullname" .)) .Values.tls.helmSelfSigned.serviceAccount.name -}}
{{- else -}}
{{- required "tls.helmSelfSigned.serviceAccount.name is required when create=false" .Values.tls.helmSelfSigned.serviceAccount.name -}}
{{- end -}}
{{- end -}}

{{- define "kafka-kraft.selfSignedClientSecretName" -}}
{{- if .secretName -}}
{{- .secretName -}}
{{- else -}}
{{- include "kafka-kraft.boundedName" (printf "%s-client-%s-tls" (include "kafka-kraft.fullname" .root) .name) -}}
{{- end -}}
{{- end -}}

{{- define "kafka-kraft.internalControllerPrincipal" -}}
{{- printf "controller.%s.svc.%s" .Release.Namespace .Values.clusterDomain -}}
{{- end -}}

{{- define "kafka-kraft.internalBrokerPrincipal" -}}
{{- printf "broker.%s.svc.%s" .Release.Namespace .Values.clusterDomain -}}
{{- end -}}

{{- define "kafka-kraft.aclAdminSecretName" -}}
{{- if .Values.authorization.aclBootstrap.adminSecretName -}}
{{- .Values.authorization.aclBootstrap.adminSecretName -}}
{{- else if eq .Values.tls.provider "helmSelfSigned" -}}
{{- $name := "" -}}
{{- $root := . -}}
{{- range .Values.tls.helmSelfSigned.clientCertificates -}}
{{- if eq .name $root.Values.authorization.aclBootstrap.adminPrincipal -}}
{{- $name = include "kafka-kraft.selfSignedClientSecretName" (dict "root" $root "name" .name "secretName" .secretName) -}}
{{- end -}}
{{- end -}}
{{- required "authorization.aclBootstrap.adminPrincipal must match a helmSelfSigned client certificate or adminSecretName must be set" $name -}}
{{- else -}}
{{- required "authorization.aclBootstrap.adminSecretName is required for non-helmSelfSigned TLS providers" .Values.authorization.aclBootstrap.adminSecretName -}}
{{- end -}}
{{- end -}}

{{- define "kafka-kraft.controllerBootstrapServers" -}}
{{- printf "%s.%s.svc.%s:%v" (include "kafka-kraft.controllerHeadless" .) .Release.Namespace .Values.clusterDomain .Values.listeners.controller.port -}}
{{- end -}}

{{- define "kafka-kraft.podSecurityContext" -}}
{{- $isOpenShift := .Capabilities.APIVersions.Has "security.openshift.io/v1" -}}
{{- $adapt := eq .Values.compatibility.openshift.adaptSecurityContext "force" -}}
{{- if and (eq .Values.compatibility.openshift.adaptSecurityContext "auto") $isOpenShift -}}{{- $adapt = true -}}{{- end -}}
{{- if $adapt -}}
{{- omit .Values.podSecurityContext "fsGroup" "fsGroupChangePolicy" | toYaml -}}
{{- else -}}{{- toYaml .Values.podSecurityContext -}}{{- end -}}
{{- end -}}
