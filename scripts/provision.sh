#!/bin/sh

PATH="/opt/jq:${PATH}"
export PATH
set -eu

SCRIPT_DIR=/scripts
. "${SCRIPT_DIR}/logger.sh"
. "${SCRIPT_DIR}/validation.sh"
. "${SCRIPT_DIR}/initialization.sh"
. "${SCRIPT_DIR}/forgejo.sh"
. "${SCRIPT_DIR}/kubernetes.sh"

exec 3>&1

initialization::initialize
logger::log "Starting Forgejo pat-provisioner"

forgejo::wait_until_ready
forgejo::load_admin_credentials
forgejo::ensure_organization
forgejo::ensure_account
forgejo::ensure_team_and_membership
kubernetes::ensure_output_secrets

logger::log "Forgejo pat-provisioner completed successfully"
