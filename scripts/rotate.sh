#!/usr/bin/env bash
# Rotate the NordVPN exit IP (reconnect to a different server, same country).
# Uses Gluetun's control server on the VM.
#
# Usage:
#   ./scripts/rotate.sh
#
# Reads VM_IP, CONTROL_PORT, CONTROL_API_KEY from gcp/deploy.env (or env vars).

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
DEPLOY_ENV="${REPO_ROOT}/gcp/deploy.env"

log() { printf "\033[1;34m[rotate]\033[0m %s\n" "$*"; }
die() { printf "\033[1;31m[rotate]\033[0m %s\n" "$*" >&2; exit 1; }

if [[ -f "${DEPLOY_ENV}" ]]; then
  # shellcheck disable=SC1090
  set -a; source "${DEPLOY_ENV}"; set +a
fi

CONTROL_PORT="${CONTROL_PORT:-8000}"

if [[ -z "${VM_IP:-}" && -n "${VM_NAME:-}" && -n "${GCP_ZONE:-}" ]]; then
  log "Looking up VM external IP via gcloud..."
  VM_IP="$(gcloud compute instances describe "${VM_NAME}" --zone "${GCP_ZONE}" \
            --format='get(networkInterfaces[0].accessConfigs[0].natIP)' 2>/dev/null || true)"
fi

[[ -n "${VM_IP:-}" ]] || die "VM_IP not set and could not be resolved."
[[ -n "${CONTROL_API_KEY:-}" ]] || die "CONTROL_API_KEY not set (gcp/deploy.env)."

CTRL="http://${VM_IP}:${CONTROL_PORT}/v1/vpn/status"
HDR=(-H "X-API-Key: ${CONTROL_API_KEY}" -H "Content-Type: application/json")

log "Stopping VPN on ${VM_IP}..."
curl -sS --max-time 15 -X PUT "${CTRL}" "${HDR[@]}" -d '{"status":"stopped"}' >/dev/null

log "Starting VPN (new exit IP)..."
curl -sS --max-time 15 -X PUT "${CTRL}" "${HDR[@]}" -d '{"status":"running"}' >/dev/null

log "Waiting for tunnel..."
sleep 8

log "New egress IP:"
curl -sS --max-time 15 "http://${VM_IP}:${CONTROL_PORT}/v1/publicip/ip" \
  -H "X-API-Key: ${CONTROL_API_KEY}" | (command -v jq >/dev/null && jq . || cat)
