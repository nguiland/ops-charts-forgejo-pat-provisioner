#!/bin/sh

kubernetes::send_request() {
  method=$1
  url=$2
  body=${3:-}
  content_type=${4:-application/json}

  if [ -n "$body" ]; then
    HTTP_STATUS=$(
      curl --silent --show-error \
        --cacert /var/run/secrets/kubernetes.io/serviceaccount/ca.crt \
        --header "Authorization: Bearer ${KUBE_TOKEN}" \
        --header "Content-Type: ${content_type}" \
        --output "$HTTP_RESPONSE_FILE" \
        --write-out '%{http_code}' \
        --request "$method" --data "$body" "$url"
    ) || logger::error "Kubernetes API request failed: ${method}"
  else
    HTTP_STATUS=$(
      curl --silent --show-error \
        --cacert /var/run/secrets/kubernetes.io/serviceaccount/ca.crt \
        --header "Authorization: Bearer ${KUBE_TOKEN}" \
        --output "$HTTP_RESPONSE_FILE" \
        --write-out '%{http_code}' \
        --request "$method" "$url"
    ) || logger::error "Kubernetes API request failed: ${method}"
  fi
  HTTP_BODY=$(cat "$HTTP_RESPONSE_FILE")
}

kubernetes::get_secret() {
  namespace=$1
  name=$2
  kubernetes::send_request GET \
    "${KUBE_API}/api/v1/namespaces/${namespace}/secrets/${name}"
  if [ "$HTTP_STATUS" = "200" ]; then
    KUBE_SECRET_JSON=$HTTP_BODY
    return 0
  fi
  return 1
}

kubernetes::secret_managed_by_registry_provisioner() {
  [ "$(printf '%s' "$KUBE_SECRET_JSON" |
    jq -r '([.metadata.ownerReferences[]? | select(.kind == "ForgejoRegistryCredentials" and .controller == true)] | length) > 0')" = "true" ]
}

kubernetes::ensure_docker_config_secret_in_namespace() {
  namespace=$1
  username=$2
  token=$3

  if kubernetes::get_secret "$namespace" "$DOCKER_CONFIG_SECRET_NAME"; then
    if kubernetes::secret_managed_by_registry_provisioner; then
      logger::log "Forgejo Docker credentials Secret '${namespace}/${DOCKER_CONFIG_SECRET_NAME}' is already managed by ForgejoRegistryCredentials; skipping update"
      return 0
    fi
    docker_secret_exists=true
  elif [ "$HTTP_STATUS" = "404" ]; then
    docker_secret_exists=false
  else
    logger::error "Could not read Forgejo Docker credentials Secret '${namespace}/${DOCKER_CONFIG_SECRET_NAME}' (HTTP ${HTTP_STATUS})"
  fi

  docker_auth=$(printf '%s' "${username}:${token}" | base64 | tr -d '\n')
  docker_config_secret_body=$(jq -n \
    --arg name "$DOCKER_CONFIG_SECRET_NAME" \
    --arg registry "$DOCKER_REGISTRY_HOST" \
    --arg auth "$docker_auth" \
    --arg namespace "$namespace" \
    --arg registry_namespace "$REGISTRY_NAMESPACE" \
    '({auths:{($registry):{auth:$auth}}} | tojson | @base64) as $config | {
      apiVersion:"v1",
      kind:"Secret",
      metadata:(
        {name:$name} +
        (if $namespace == $registry_namespace
         then {annotations:{"registry.nguiland.org/bootstrap-namespace":$registry_namespace}}
         else {}
         end)
      ),
      type:"kubernetes.io/dockerconfigjson",
      data:{".dockerconfigjson":$config}
    }')

  logger::log "Synchronizing Forgejo Docker credentials in Secret '${namespace}/${DOCKER_CONFIG_SECRET_NAME}'"
  if [ "$docker_secret_exists" = true ]; then
    kubernetes::send_request PATCH \
      "${KUBE_API}/api/v1/namespaces/${namespace}/secrets/${DOCKER_CONFIG_SECRET_NAME}" \
      "$docker_config_secret_body" "application/merge-patch+json"
    [ "$HTTP_STATUS" = "200" ] ||
      logger::error "Could not update Forgejo Docker credentials Secret (HTTP ${HTTP_STATUS})"
  else
    kubernetes::send_request POST \
      "${KUBE_API}/api/v1/namespaces/${namespace}/secrets" \
      "$docker_config_secret_body"
    if [ "$HTTP_STATUS" = "409" ]; then
      kubernetes::send_request PATCH \
        "${KUBE_API}/api/v1/namespaces/${namespace}/secrets/${DOCKER_CONFIG_SECRET_NAME}" \
        "$docker_config_secret_body" "application/merge-patch+json"
    fi
    [ "$HTTP_STATUS" = "201" ] || [ "$HTTP_STATUS" = "200" ] ||
      logger::error "Could not create Forgejo Docker credentials Secret (HTTP ${HTTP_STATUS})"
  fi

  unset docker_auth docker_config_secret_body docker_secret_exists
}

kubernetes::ensure_docker_config_secret() {
  old_ifs=$IFS
  IFS=','
  for namespace in $DOCKER_CONFIG_SECRET_NAMESPACES; do
    IFS=$old_ifs
    namespace=$(printf '%s' "$namespace" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
    [ -n "$namespace" ] || continue
    kubernetes::ensure_docker_config_secret_in_namespace "$namespace" "$1" "$2"
  done
  IFS=$old_ifs
}

kubernetes::load_pat_secret() {
  pat_secret_exists=false
  pat_secret_managed_by_controller=false
  pat_secret_existing_username=""
  existing_pat=""
  pat_secret_existing_scopes=""

  if kubernetes::get_secret "$PAT_SECRET_NAMESPACE" "$PAT_SECRET_NAME"; then
    pat_secret_exists=true
    if kubernetes::secret_managed_by_registry_provisioner; then
      pat_secret_managed_by_controller=true
    fi
    pat_secret_existing_username=$(printf '%s' "$KUBE_SECRET_JSON" |
      jq -r --arg key "$PAT_SECRET_USERNAME_KEY" '.data[$key] // "" | @base64d')
    existing_pat=$(printf '%s' "$KUBE_SECRET_JSON" |
      jq -r --arg key "$PAT_SECRET_TOKEN_KEY" '.data[$key] // "" | @base64d')
    pat_secret_existing_scopes=$(printf '%s' "$KUBE_SECRET_JSON" |
      jq -r '.metadata.annotations["forgejo.nguiland.org/token-scopes"] // ""')
  elif [ "$HTTP_STATUS" != "404" ]; then
    logger::error "Could not read destination Secret (HTTP ${HTTP_STATUS})"
  fi

  if [ -n "$existing_pat" ] && [ "$pat_secret_existing_username" != "$ACCOUNT_USERNAME" ]; then
    logger::error "Destination Secret contains a token but does not identify the configured account; refusing to reuse or overwrite it"
  fi
  if [ -n "$pat_secret_existing_username" ] && [ "$pat_secret_existing_username" != "$ACCOUNT_USERNAME" ]; then
    logger::error "Destination Secret already belongs to a different username; refusing to overwrite it"
  fi
}

kubernetes::resolve_pat() {
  if [ -n "${1:-}" ]; then
    if forgejo::validate_token "$1"; then
      if [ "${2:-}" = "$TOKEN_SCOPES" ]; then
        logger::log "Reusing the existing token from the destination Secret"
        printf '%s' "$1"
        return
      fi
      logger::log "Existing token scopes are missing or differ from configuration; replacing the token"
    else
      logger::log "Existing token is invalid; replacing it"
    fi
  fi

  forgejo::revoke_token "$TOKEN_NAME"
  forgejo::generate_token
}

kubernetes::write_pat_secret() {
  username_b64=$(printf '%s' "$ACCOUNT_USERNAME" | base64 | tr -d '\n')
  pat_b64=$(printf '%s' "$1" | base64 | tr -d '\n')
  pat_secret_body=$(jq -n \
    --arg name "$PAT_SECRET_NAME" \
    --arg type "$PAT_SECRET_TYPE" \
    --arg scopes "$TOKEN_SCOPES" \
    --arg pat_namespace "$PAT_SECRET_NAMESPACE" \
    --arg registry_namespace "$REGISTRY_NAMESPACE" \
    --arg username_key "$PAT_SECRET_USERNAME_KEY" \
    --arg token_key "$PAT_SECRET_TOKEN_KEY" \
    --arg username "$username_b64" \
    --arg token "$pat_b64" \
    '{
      apiVersion:"v1",
      kind:"Secret",
      metadata:{
        name:$name,
        annotations:(
          {"forgejo.nguiland.org/token-scopes":$scopes} +
          (if $pat_namespace == $registry_namespace
           then {"registry.nguiland.org/bootstrap-namespace":$registry_namespace}
           else {}
           end)
        )
      },
      type:$type,
      data:{($username_key):$username, ($token_key):$token}
    }')

  if [ "$2" = true ]; then
    kubernetes::send_request PATCH \
      "${KUBE_API}/api/v1/namespaces/${PAT_SECRET_NAMESPACE}/secrets/${PAT_SECRET_NAME}" \
      "$pat_secret_body" "application/merge-patch+json"
    [ "$HTTP_STATUS" = "200" ] ||
      logger::error "Failed to update destination Secret (HTTP ${HTTP_STATUS})"
  else
    kubernetes::send_request POST \
      "${KUBE_API}/api/v1/namespaces/${PAT_SECRET_NAMESPACE}/secrets" \
      "$pat_secret_body"
    if [ "$HTTP_STATUS" = "409" ]; then
      # Handle a concurrent create by patching only the configured Secret.
      kubernetes::send_request PATCH \
        "${KUBE_API}/api/v1/namespaces/${PAT_SECRET_NAMESPACE}/secrets/${PAT_SECRET_NAME}" \
        "$pat_secret_body" "application/merge-patch+json"
    fi
    [ "$HTTP_STATUS" = "201" ] || [ "$HTTP_STATUS" = "200" ] ||
      logger::error "Failed to create destination Secret (HTTP ${HTTP_STATUS})"
  fi

  unset pat_secret_body pat_b64 username_b64
}

kubernetes::ensure_pat_secret() {
  logger::log "Checking destination Secret '${PAT_SECRET_NAMESPACE}/${PAT_SECRET_NAME}'"
  kubernetes::load_pat_secret
  if [ "$pat_secret_managed_by_controller" = true ]; then
    logger::log "PAT Secret '${PAT_SECRET_NAMESPACE}/${PAT_SECRET_NAME}' is already managed by ForgejoRegistryCredentials; skipping update"
    printf '%s' "$existing_pat"
    unset existing_pat
    return 0
  fi
  pat=$(kubernetes::resolve_pat "$existing_pat" "$pat_secret_existing_scopes")
  kubernetes::write_pat_secret "$pat" "$pat_secret_exists"

  logger::log "PAT Secret synchronized successfully"
  printf '%s' "$pat"
  unset pat existing_pat
}

kubernetes::ensure_output_secrets() {
  pat=$(kubernetes::ensure_pat_secret)
  [ -n "$pat" ] ||
    logger::error "PAT Secret reconciliation returned an empty token"
  kubernetes::ensure_docker_config_secret "$ACCOUNT_USERNAME" "$pat"
  unset pat
  logger::log "PAT and Forgejo Docker credential Secrets synchronized successfully"
}
