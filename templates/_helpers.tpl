{{- define "forgejo-pat-provisioner.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{- define "forgejo-pat-provisioner.fullname" -}}
{{- if .Values.fullnameOverride -}}
{{- .Values.fullnameOverride | trunc 63 | trimSuffix "-" -}}
{{- else -}}
{{- printf "%s-%s" .Release.Name (include "forgejo-pat-provisioner.name" .) | trunc 63 | trimSuffix "-" -}}
{{- end -}}
{{- end -}}

{{- define "forgejo-pat-provisioner.chart" -}}
{{- printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{- define "forgejo-pat-provisioner.labels" -}}
helm.sh/chart: {{ include "forgejo-pat-provisioner.chart" . }}
app.kubernetes.io/name: {{ include "forgejo-pat-provisioner.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end -}}

{{- define "forgejo-pat-provisioner.selectorLabels" -}}
app.kubernetes.io/name: {{ include "forgejo-pat-provisioner.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end -}}

{{- define "forgejo-pat-provisioner.serviceAccountName" -}}
{{- if .Values.serviceAccount.create -}}
{{- default (include "forgejo-pat-provisioner.fullname" .) .Values.serviceAccount.name -}}
{{- else -}}
{{- required "serviceAccount.name is required when serviceAccount.create is false" .Values.serviceAccount.name -}}
{{- end -}}
{{- end -}}

{{- define "forgejo-pat-provisioner.dockerConfigSecretNamespaces" -}}
{{- $primary := default .Values.patSecret.namespace .Values.dockerConfigSecret.namespace -}}
{{- $seen := dict -}}
{{- $namespaces := list -}}
{{- range (concat (list $primary) (.Values.dockerConfigSecret.additionalNamespaces | default list)) -}}
{{- $ns := trim . -}}
{{- if and $ns (not (hasKey $seen $ns)) -}}
{{- $_ := set $seen $ns true -}}
{{- $namespaces = append $namespaces $ns -}}
{{- end -}}
{{- end -}}
{{- join "," $namespaces -}}
{{- end -}}

{{- define "forgejo-pat-provisioner.image" -}}
{{- printf "%s:%s" .Values.image.repository .Values.image.tag -}}
{{- end -}}

{{- define "forgejo-pat-provisioner.podSpec" -}}
restartPolicy: Never
serviceAccountName: {{ include "forgejo-pat-provisioner.serviceAccountName" . }}
automountServiceAccountToken: {{ .Values.serviceAccount.automount }}
securityContext:
  {{- toYaml .Values.podSecurityContext | nindent 2 }}
containers:
  - name: provisioner
    image: {{ include "forgejo-pat-provisioner.image" . | quote }}
    imagePullPolicy: {{ .Values.image.pullPolicy }}
    command: ["/bin/sh", "-c"]
    args:
      - |
        set -eu
        exec /bin/sh /scripts/provision.sh
    env:
      - name: FORGEJO_URL
        value: {{ .Values.forgejo.url | quote }}
      - name: FORGEJO_CONFIG_PATH
        value: {{ .Values.forgejo.configPath | quote }}
      - name: FORGEJO_ADMIN_SECRET_NAME
        value: {{ .Values.forgejo.adminSecret.name | quote }}
      - name: FORGEJO_ADMIN_SECRET_NAMESPACE
        value: {{ .Values.forgejo.adminSecret.namespace | quote }}
      - name: FORGEJO_ADMIN_USERNAME_KEY
        value: {{ .Values.forgejo.adminSecret.usernameKey | quote }}
      - name: FORGEJO_ADMIN_PASSWORD_KEY
        value: {{ .Values.forgejo.adminSecret.passwordKey | quote }}
      - name: ORGANIZATION_NAME
        value: {{ .Values.organization.name | quote }}
      - name: ORGANIZATION_VISIBILITY
        value: {{ .Values.organization.visibility | quote }}
      - name: ORGANIZATION_DESCRIPTION
        value: {{ .Values.organization.description | quote }}
      - name: ORGANIZATION_TEAM_NAME
        value: {{ .Values.organization.team.name | quote }}
      - name: ORGANIZATION_TEAM_PERMISSION
        value: {{ .Values.organization.team.permission | quote }}
      - name: ORGANIZATION_TEAM_ALL_REPOSITORIES
        value: {{ .Values.organization.team.includesAllRepositories | toJson | quote }}
      - name: REGISTRY_NAMESPACE
        value: {{ .Values.registryProvisioner.namespace | quote }}
      - name: ACCOUNT_USERNAME
        value: {{ .Values.account.username | quote }}
      - name: ACCOUNT_EMAIL
        value: {{ .Values.account.email | quote }}
      - name: ACCOUNT_FULL_NAME
        value: {{ .Values.account.fullName | quote }}
      - name: TOKEN_NAME
        value: {{ .Values.token.name | quote }}
      - name: TOKEN_SCOPES
        value: {{ join "," .Values.token.scopes | quote }}
      - name: PAT_SECRET_NAMESPACE
        value: {{ .Values.patSecret.namespace | quote }}
      - name: PAT_SECRET_NAME
        value: {{ .Values.patSecret.name | quote }}
      - name: PAT_SECRET_TYPE
        value: {{ .Values.patSecret.type | quote }}
      - name: PAT_SECRET_USERNAME_KEY
        value: {{ .Values.patSecret.usernameKey | quote }}
      - name: PAT_SECRET_TOKEN_KEY
        value: {{ .Values.patSecret.tokenKey | quote }}
      - name: DOCKER_CONFIG_SECRET_NAME
        value: {{ .Values.dockerConfigSecret.name | quote }}
      - name: DOCKER_CONFIG_SECRET_NAMESPACES
        value: {{ include "forgejo-pat-provisioner.dockerConfigSecretNamespaces" . | quote }}
      - name: DOCKER_REGISTRY_HOST
        value: {{ .Values.dockerConfigSecret.registryHost | quote }}
      - name: READINESS_ATTEMPTS
        value: {{ .Values.job.readinessAttempts | quote }}
      - name: READINESS_INTERVAL_SECONDS
        value: {{ .Values.job.readinessIntervalSeconds | quote }}
      - name: KUBERNETES_NAMESPACE
        value: {{ .Release.Namespace | quote }}
    securityContext:
      {{- toYaml .Values.securityContext | nindent 6 }}
    resources:
      {{- toYaml .Values.resources | nindent 6 }}
    volumeMounts:
      - name: scripts
        mountPath: /scripts
        readOnly: true
      - name: forgejo-data
        mountPath: {{ .Values.forgejo.storage.mountPath | quote }}
        readOnly: true
      - name: jq
        mountPath: /opt/jq
        readOnly: true
volumes:
  - name: scripts
    configMap:
      name: {{ include "forgejo-pat-provisioner.fullname" . }}
      defaultMode: 0555
  - name: forgejo-data
    persistentVolumeClaim:
      claimName: {{ .Values.forgejo.storage.claimName | quote }}
  - name: jq
    image:
      reference: {{ .Values.jq.image.reference | quote }}
      pullPolicy: {{ .Values.jq.image.pullPolicy | default "IfNotPresent" }}
{{- end -}}
