#!/bin/sh

forgejo::send_request() {
  method=$1
  url=$2
  body=${3:-}

  if [ -n "$body" ]; then
    HTTP_STATUS=$(
      curl --silent --show-error \
        --config "$ADMIN_CREDENTIALS_FILE" \
        --output "$HTTP_RESPONSE_FILE" \
        --write-out '%{http_code}' \
        --request "$method" \
        --header "Content-Type: application/json" \
        --data "$body" "$url"
    ) || logger::error "Forgejo API request failed: ${method} ${url}"
  else
    HTTP_STATUS=$(
      curl --silent --show-error \
        --config "$ADMIN_CREDENTIALS_FILE" \
        --output "$HTTP_RESPONSE_FILE" \
        --write-out '%{http_code}' \
        --request "$method" "$url"
    ) || logger::error "Forgejo API request failed: ${method} ${url}"
  fi
  HTTP_BODY=$(cat "$HTTP_RESPONSE_FILE")
}

forgejo::validate_token() {
  validation_token=$1
  credentials_file="${WORK_DIR}/token-validation-header"

  # Keep the PAT out of curl's command-line arguments.
  (
    umask 077
    printf 'Authorization: token %s\n' "$validation_token" > "$credentials_file"
  ) || logger::error "Could not create temporary token credentials file"

  HTTP_STATUS=$(
    curl --silent --show-error \
      --header "@${credentials_file}" \
      --output "$HTTP_RESPONSE_FILE" \
      --write-out '%{http_code}' \
      "${FORGEJO_URL}/api/v1/user"
  )
  curl_status=$?

  rm -f "$credentials_file"

  [ "$curl_status" -eq 0 ] ||
    logger::error "Could not validate the Forgejo access token"

  HTTP_BODY=$(cat "$HTTP_RESPONSE_FILE")

  case "$HTTP_STATUS" in
    200)
      token_username=$(printf '%s' "$HTTP_BODY" | jq -er '.login') ||
        logger::error "Could not identify the owner of the Forgejo access token"

      [ "$token_username" = "$ACCOUNT_USERNAME" ] ||
        logger::error "Forgejo access token belongs to a different account"

      return 0
      ;;
    401)
      return 1
      ;;
    *)
      logger::error "Could not validate the Forgejo access token (HTTP ${HTTP_STATUS})"
      ;;
  esac
}

forgejo::load_admin_credentials() {
  logger::log "Loading Forgejo administrator credentials"
  kubernetes::get_secret "$FORGEJO_ADMIN_SECRET_NAMESPACE" "$FORGEJO_ADMIN_SECRET_NAME" \
    || logger::error "Could not read Forgejo administrator Secret"

  FORGEJO_ADMIN_USERNAME=$(printf '%s' "$KUBE_SECRET_JSON" |
    jq -er --arg key "$FORGEJO_ADMIN_USERNAME_KEY" '.data[$key] | @base64d') ||
    logger::error "Administrator Secret is missing key ${FORGEJO_ADMIN_USERNAME_KEY}"
  FORGEJO_ADMIN_PASSWORD=$(printf '%s' "$KUBE_SECRET_JSON" |
    jq -er --arg key "$FORGEJO_ADMIN_PASSWORD_KEY" '.data[$key] | @base64d') ||
    logger::error "Administrator Secret is missing key ${FORGEJO_ADMIN_PASSWORD_KEY}"

  [ -n "$FORGEJO_ADMIN_USERNAME" ] || logger::error "Forgejo administrator username is empty"
  [ -n "$FORGEJO_ADMIN_PASSWORD" ] || logger::error "Forgejo administrator password is empty"

  # Store credentials in a private curl config file, not in curl's arguments.
  encoded_credentials=$(printf '%s' "${FORGEJO_ADMIN_USERNAME}:${FORGEJO_ADMIN_PASSWORD}" | base64 | tr -d '\n')
  printf 'header = "Authorization: Basic %s"\n' "$encoded_credentials" > "$ADMIN_CREDENTIALS_FILE"
  chmod 0600 "$ADMIN_CREDENTIALS_FILE"
  unset FORGEJO_ADMIN_PASSWORD encoded_credentials
}

forgejo::wait_until_ready() {
  logger::log "Waiting for Forgejo at ${FORGEJO_URL}"
  attempt=1
  while [ "$attempt" -le "$READINESS_ATTEMPTS" ]; do
    status=$(
      curl --silent --output /dev/null --write-out '%{http_code}' \
        "${FORGEJO_URL}/api/v1/version" || true
    )
    if [ "$status" = "200" ]; then
      logger::log "Forgejo is ready"
      return 0
    fi
    logger::log "Forgejo is not ready yet (attempt ${attempt}/${READINESS_ATTEMPTS})"
    attempt=$((attempt + 1))
    if [ "$attempt" -le "$READINESS_ATTEMPTS" ]; then
      sleep "$READINESS_INTERVAL_SECONDS"
    fi
  done
  logger::error "Forgejo did not become ready after ${READINESS_ATTEMPTS} attempts"
}

forgejo::ensure_organization() {
  url="${FORGEJO_URL}/api/v1/orgs/${ORGANIZATION_NAME}"
  forgejo::send_request GET "$url"

  case "$HTTP_STATUS" in
    200)
      logger::log "Organization '${ORGANIZATION_NAME}' already exists"
      ;;
    404)
      logger::log "Creating organization '${ORGANIZATION_NAME}'"
      body=$(jq -n \
        --arg username "$ORGANIZATION_NAME" \
        --arg visibility "$ORGANIZATION_VISIBILITY" \
        --arg description "${ORGANIZATION_DESCRIPTION:-}" \
        '{username:$username, visibility:$visibility, description:$description}')
      forgejo::send_request POST "${FORGEJO_URL}/api/v1/orgs" "$body"
      [ "$HTTP_STATUS" = "201" ] ||
        logger::error "Failed to create organization '${ORGANIZATION_NAME}' (HTTP ${HTTP_STATUS})"
      logger::log "Organization '${ORGANIZATION_NAME}' created"
      ;;
    *)
      logger::error "Could not check organization '${ORGANIZATION_NAME}' (HTTP ${HTTP_STATUS})"
      ;;
  esac
}

forgejo::ensure_account() {
  url="${FORGEJO_URL}/api/v1/users/${ACCOUNT_USERNAME}"
  forgejo::send_request GET "$url"
  account_marker="managed-by=forgejo-registry-provisioner;namespace=${REGISTRY_NAMESPACE}"

  case "$HTTP_STATUS" in
    200)
      existing_marker=$(printf '%s' "$HTTP_BODY" | jq -r '.description // ""')
      [ "$existing_marker" = "$account_marker" ] ||
        logger::error "Forgejo account '${ACCOUNT_USERNAME}' exists but is not marked as managed for namespace '${REGISTRY_NAMESPACE}'; refusing to adopt it"
      account_is_admin=$(printf '%s' "$HTTP_BODY" | jq -r '.is_admin // false')
      account_is_active=$(printf '%s' "$HTTP_BODY" | jq -r '.active // false')
      account_is_restricted=$(printf '%s' "$HTTP_BODY" | jq -r '.restricted // false')
      [ "$account_is_admin" = "false" ] &&
        [ "$account_is_active" = "true" ] &&
        [ "$account_is_restricted" = "false" ] ||
        logger::error "Managed Forgejo account '${ACCOUNT_USERNAME}' must be active, unrestricted, and non-administrator"
      logger::log "Forgejo account '${ACCOUNT_USERNAME}' is already marked for registry-provisioner management"
      ;;
    404)
      logger::log "Creating Forgejo account '${ACCOUNT_USERNAME}'"
      # Forgejo generates a random password, but this provisioner does not
      # retrieve or distribute it. The account uses its provisioned PAT.
      forgejo admin --config "$FORGEJO_CONFIG_PATH" user create \
        --username "$ACCOUNT_USERNAME" \
        --email "$ACCOUNT_EMAIL" \
        --fullname "${ACCOUNT_FULL_NAME:-}" \
        --random-password \
        --must-change-password=false \
        > "${WORK_DIR}/account-create-output" \
        2> "${WORK_DIR}/account-create-error" ||
        logger::error "Failed to create Forgejo account '${ACCOUNT_USERNAME}' (CLI error; details withheld)"
      body=$(jq -n --arg description "$account_marker" '{description:$description}')
      forgejo::send_request PATCH \
        "${FORGEJO_URL}/api/v1/admin/users/${ACCOUNT_USERNAME}" "$body"
      [ "$HTTP_STATUS" = "200" ] ||
        logger::error "Failed to mark Forgejo account '${ACCOUNT_USERNAME}' for registry-provisioner management (HTTP ${HTTP_STATUS})"
      logger::log "Forgejo account '${ACCOUNT_USERNAME}' created"
      ;;
    *)
      logger::error "Could not check Forgejo account '${ACCOUNT_USERNAME}' (HTTP ${HTTP_STATUS})"
      ;;
  esac
}

forgejo::ensure_team_and_membership() {
  logger::log "Ensuring organization team '${ORGANIZATION_TEAM_NAME}'"
  forgejo::send_request GET "${FORGEJO_URL}/api/v1/orgs/${ORGANIZATION_NAME}/teams"
  [ "$HTTP_STATUS" = "200" ] ||
    logger::error "Could not list teams for organization '${ORGANIZATION_NAME}' (HTTP ${HTTP_STATUS})"

  team_id=$(printf '%s' "$HTTP_BODY" |
    jq -er --arg name "$ORGANIZATION_TEAM_NAME" '.[] | select(.name == $name) | .id' |
    head -n 1 || true)
  team_marker="managed-by=forgejo-registry-provisioner;namespace=${REGISTRY_NAMESPACE};purpose=package-publishers"

  team_body=$(jq -n \
    --arg name "$ORGANIZATION_TEAM_NAME" \
    --arg description "$team_marker" \
    --arg permission "$ORGANIZATION_TEAM_PERMISSION" \
    '{
      name: $name,
      description: $description,
      permission: $permission,
      includes_all_repositories: false,
      can_create_org_repo: false,
      units_map: {
        "repo.code": "none",
        "repo.issues": "none",
        "repo.ext_issues": "none",
        "repo.wiki": "none",
        "repo.ext_wiki": "none",
        "repo.pulls": "none",
        "repo.releases": "none",
        "repo.projects": "none",
        "repo.packages": $permission,
        "repo.actions": "none"
      }
    }')

  if [ -z "$team_id" ]; then
    forgejo::send_request POST "${FORGEJO_URL}/api/v1/orgs/${ORGANIZATION_NAME}/teams" "$team_body"
    [ "$HTTP_STATUS" = "201" ] ||
      logger::error "Could not create organization team '${ORGANIZATION_TEAM_NAME}' (HTTP ${HTTP_STATUS})"
    team_id=$(printf '%s' "$HTTP_BODY" | jq -er '.id') ||
      logger::error "Forgejo did not return an ID for team '${ORGANIZATION_TEAM_NAME}'"
    logger::log "Created organization team '${ORGANIZATION_TEAM_NAME}'"
  else
    existing_team_marker=$(printf '%s' "$HTTP_BODY" |
      jq -r --arg id "$team_id" '.[] | select((.id | tostring) == $id) | .description // ""')
    [ "$existing_team_marker" = "$team_marker" ] ||
      logger::error "Organization team '${ORGANIZATION_TEAM_NAME}' exists but is not marked for registry-provisioner management; refusing to adopt it"
  fi

  forgejo::send_request PATCH "${FORGEJO_URL}/api/v1/teams/${team_id}" "$team_body"
  [ "$HTTP_STATUS" = "200" ] ||
    logger::error "Could not reconcile organization team '${ORGANIZATION_TEAM_NAME}' (HTTP ${HTTP_STATUS})"
  logger::log "Organization team '${ORGANIZATION_TEAM_NAME}' is reconciled for package-only publishing"

  forgejo::send_request PUT "${FORGEJO_URL}/api/v1/teams/${team_id}/members/${ACCOUNT_USERNAME}"
  case "$HTTP_STATUS" in
    204|200)
      logger::log "Ensured '${ACCOUNT_USERNAME}' is a member of team '${ORGANIZATION_TEAM_NAME}'"
      ;;
    *)
      logger::error "Could not add '${ACCOUNT_USERNAME}' to team '${ORGANIZATION_TEAM_NAME}' (HTTP ${HTTP_STATUS})"
      ;;
  esac
}

forgejo::generate_token() {
  logger::log "Generating Forgejo access token '${TOKEN_NAME}'"
  token=$(
    forgejo admin --config "$FORGEJO_CONFIG_PATH" user generate-access-token \
      --username "$ACCOUNT_USERNAME" \
      --token-name "$TOKEN_NAME" \
      --scopes "$TOKEN_SCOPES" \
      --raw 2> "${WORK_DIR}/token-error"
  ) || logger::error "Failed to generate Forgejo access token (CLI error; details withheld)"

  [ -n "$token" ] || logger::error "Forgejo generated an empty access token"
  forgejo::validate_token "$token" ||
    logger::error "Newly generated Forgejo access token was rejected"
  printf '%s' "$token"
}

forgejo::revoke_token() {
  target_token_name=$1

  logger::log "Looking up Forgejo access token '${target_token_name}'"

  forgejo::send_request GET \
    "${FORGEJO_URL}/api/v1/users/${ACCOUNT_USERNAME}/tokens"

  [ "$HTTP_STATUS" = "200" ] ||
    logger::error "Could not list access tokens for '${ACCOUNT_USERNAME}' (HTTP ${HTTP_STATUS})"

  matching_token_ids=$(printf '%s' "$HTTP_BODY" |
    jq -r --arg name "$target_token_name" \
      '.[] | select(.name == $name) | .id')

  if [ -z "$matching_token_ids" ]; then
    logger::log "No existing Forgejo access token named '${target_token_name}' was found"
    return 0
  fi

  case "$matching_token_ids" in
    *[!0-9]*)
      logger::error "Found multiple or invalid IDs for Forgejo access token '${target_token_name}'"
      ;;
  esac

  logger::log "Revoking Forgejo access token '${target_token_name}'"

  forgejo::send_request DELETE \
    "${FORGEJO_URL}/api/v1/users/${ACCOUNT_USERNAME}/tokens/${matching_token_ids}"

  [ "$HTTP_STATUS" = "204" ] ||
    logger::error "Could not revoke Forgejo access token '${target_token_name}' (HTTP ${HTTP_STATUS})"

  logger::log "Forgejo access token '${target_token_name}' revoked"
}
