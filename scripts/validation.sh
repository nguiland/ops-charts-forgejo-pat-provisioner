#!/bin/sh

validation::require_value() {
  value=$1
  name=$2
  [ -n "$value" ] || logger::error "Required environment variable ${name} is missing"
}

validation::require_configuration() {
  validation::require_value "${FORGEJO_URL:-}" FORGEJO_URL
  validation::require_value "${FORGEJO_CONFIG_PATH:-}" FORGEJO_CONFIG_PATH
  validation::require_value "${FORGEJO_ADMIN_SECRET_NAME:-}" FORGEJO_ADMIN_SECRET_NAME
  validation::require_value "${FORGEJO_ADMIN_SECRET_NAMESPACE:-}" FORGEJO_ADMIN_SECRET_NAMESPACE
  validation::require_value "${FORGEJO_ADMIN_USERNAME_KEY:-}" FORGEJO_ADMIN_USERNAME_KEY
  validation::require_value "${FORGEJO_ADMIN_PASSWORD_KEY:-}" FORGEJO_ADMIN_PASSWORD_KEY
  validation::require_value "${ORGANIZATION_NAME:-}" ORGANIZATION_NAME
  validation::require_value "${ORGANIZATION_VISIBILITY:-}" ORGANIZATION_VISIBILITY
  validation::require_value "${ORGANIZATION_TEAM_NAME:-}" ORGANIZATION_TEAM_NAME
  validation::require_value "${ORGANIZATION_TEAM_PERMISSION:-}" ORGANIZATION_TEAM_PERMISSION
  [ "$ORGANIZATION_TEAM_PERMISSION" = "write" ] ||
    logger::error "ORGANIZATION_TEAM_PERMISSION must be 'write' to match the registry provisioner"
  [ "${ORGANIZATION_TEAM_ALL_REPOSITORIES:-}" = "false" ] ||
    logger::error "ORGANIZATION_TEAM_ALL_REPOSITORIES must be false to match the registry provisioner"
  validation::require_value "${REGISTRY_NAMESPACE:-}" REGISTRY_NAMESPACE
  validation::require_value "${ACCOUNT_USERNAME:-}" ACCOUNT_USERNAME
  validation::require_value "${ACCOUNT_EMAIL:-}" ACCOUNT_EMAIL
  validation::require_value "${TOKEN_NAME:-}" TOKEN_NAME
  validation::require_value "${TOKEN_SCOPES:-}" TOKEN_SCOPES
  validation::require_value "${PAT_SECRET_NAMESPACE:-}" PAT_SECRET_NAMESPACE
  validation::require_value "${PAT_SECRET_NAME:-}" PAT_SECRET_NAME
  validation::require_value "${PAT_SECRET_TYPE:-}" PAT_SECRET_TYPE
  validation::require_value "${PAT_SECRET_USERNAME_KEY:-}" PAT_SECRET_USERNAME_KEY
  validation::require_value "${PAT_SECRET_TOKEN_KEY:-}" PAT_SECRET_TOKEN_KEY
  validation::require_value "${DOCKER_CONFIG_SECRET_NAMESPACES:-}" DOCKER_CONFIG_SECRET_NAMESPACES
  validation::require_value "${DOCKER_CONFIG_SECRET_NAME:-}" DOCKER_CONFIG_SECRET_NAME
  validation::require_value "${DOCKER_REGISTRY_HOST:-}" DOCKER_REGISTRY_HOST
  [ "$PAT_SECRET_NAME" != "$DOCKER_CONFIG_SECRET_NAME" ] ||
    logger::error "PAT_SECRET_NAME and DOCKER_CONFIG_SECRET_NAME must be different"
  validation::require_value "${READINESS_ATTEMPTS:-}" READINESS_ATTEMPTS
  validation::require_value "${READINESS_INTERVAL_SECONDS:-}" READINESS_INTERVAL_SECONDS
  validation::require_value "${KUBERNETES_NAMESPACE:-}" KUBERNETES_NAMESPACE
}

validation::require_runtime() {
  [ -r "$FORGEJO_CONFIG_PATH" ] ||
    logger::error "Forgejo configuration is not readable at ${FORGEJO_CONFIG_PATH}"

  [ -r /var/run/secrets/kubernetes.io/serviceaccount/token ] ||
    logger::error "Kubernetes service account token is unavailable"

  [ -r /var/run/secrets/kubernetes.io/serviceaccount/ca.crt ] ||
    logger::error "Kubernetes service account CA is unavailable"
}
