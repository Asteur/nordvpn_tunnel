#!/usr/bin/env bash
# Tear down everything created by gcp/deploy.sh.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENV_FILE="${SCRIPT_DIR}/deploy.env"

log()  { printf "\033[1;34m[destroy]\033[0m %s\n" "$*"; }
warn() { printf "\033[1;33m[destroy]\033[0m %s\n" "$*" >&2; }
die()  { printf "\033[1;31m[destroy]\033[0m %s\n" "$*" >&2; exit 1; }

[[ -f "${ENV_FILE}" ]] || die "Missing ${ENV_FILE}"
# shellcheck disable=SC1090
set -a; source "${ENV_FILE}"; set +a

gcloud config set project "${GCP_PROJECT}" >/dev/null

ADDRESS_NAME="${VM_NAME}-ip"
FW_PROXY_RULE="${VM_NAME}-allow-proxy"
FW_SSH_RULE="${VM_NAME}-allow-ssh"

if [[ "${1:-}" != "-y" ]]; then
  read -r -p "Delete VM ${VM_NAME}, firewall rules, and static IP in ${GCP_PROJECT}? [y/N] " ans
  [[ "${ans}" == "y" || "${ans}" == "Y" ]] || die "Aborted."
fi

if gcloud compute instances describe "${VM_NAME}" --zone "${GCP_ZONE}" >/dev/null 2>&1; then
  log "Deleting VM ${VM_NAME}..."
  gcloud compute instances delete "${VM_NAME}" --zone "${GCP_ZONE}" --quiet
else
  log "VM ${VM_NAME} not found; skipping."
fi

for rule in "${FW_PROXY_RULE}" "${FW_SSH_RULE}"; do
  if gcloud compute firewall-rules describe "${rule}" >/dev/null 2>&1; then
    log "Deleting firewall rule ${rule}..."
    gcloud compute firewall-rules delete "${rule}" --quiet
  else
    log "Firewall rule ${rule} not found; skipping."
  fi
done

if [[ "${STATIC_IP}" == "true" ]]; then
  if gcloud compute addresses describe "${ADDRESS_NAME}" --region "${GCP_REGION}" >/dev/null 2>&1; then
    log "Releasing static IP ${ADDRESS_NAME}..."
    gcloud compute addresses delete "${ADDRESS_NAME}" --region "${GCP_REGION}" --quiet
  else
    log "Static IP ${ADDRESS_NAME} not found; skipping."
  fi
fi

log "Teardown complete."
