
#!/bin/sh

initialization::initialize() {
  validation::require_configuration
  validation::require_runtime

  WORK_DIR=$(mktemp -d /tmp/forgejo-pat-provisioner.XXXXXX)
  HTTP_RESPONSE_FILE="${WORK_DIR}/response"
  ADMIN_CREDENTIALS_FILE="${WORK_DIR}/admin-credentials"
  trap 'rm -rf "$WORK_DIR"' EXIT HUP INT TERM

  FORGEJO_URL=${FORGEJO_URL%/}
  KUBE_API="https://${KUBERNETES_SERVICE_HOST}:${KUBERNETES_SERVICE_PORT_HTTPS:-443}"
  KUBE_TOKEN=$(cat /var/run/secrets/kubernetes.io/serviceaccount/token)
  [ -n "$KUBE_TOKEN" ] || logger::error "Kubernetes service account token is empty"
}
