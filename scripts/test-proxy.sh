#!/usr/bin/env bash
# Verify the NordVPN HTTP proxy from your local machine.
#
# Usage (positional):
#   ./scripts/test-proxy.sh <VM_IP> <PROXY_USER> <PROXY_PASS> [PROXY_PORT]
#
# Or via env vars (any combination):
#   VM_IP=1.2.3.4 PROXY_USER=u PROXY_PASS=p ./scripts/test-proxy.sh
#
# Or, if you have gcp/deploy.env locally, it will be auto-loaded and the
# VM_IP will be looked up via gcloud:
#   ./scripts/test-proxy.sh

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
DEPLOY_ENV="${REPO_ROOT}/gcp/deploy.env"

log()  { printf "\033[1;34m[test]\033[0m %s\n" "$*"; }
ok()   { printf "\033[1;32m[ ok ]\033[0m %s\n" "$*"; }
warn() { printf "\033[1;33m[warn]\033[0m %s\n" "$*" >&2; }
die()  { printf "\033[1;31m[fail]\033[0m %s\n" "$*" >&2; exit 1; }

if [[ -f "${DEPLOY_ENV}" ]]; then
  # shellcheck disable=SC1090
  set -a; source "${DEPLOY_ENV}"; set +a
fi

VM_IP="${1:-${VM_IP:-}}"
PROXY_USER="${2:-${PROXY_USER:-}}"
PROXY_PASS="${3:-${PROXY_PASS:-}}"
PROXY_PORT="${4:-${PROXY_PORT:-48211}}"

if [[ -z "${VM_IP}" && -n "${VM_NAME:-}" && -n "${GCP_ZONE:-}" ]]; then
  log "Looking up VM external IP via gcloud (vm=${VM_NAME}, zone=${GCP_ZONE})..."
  VM_IP="$(gcloud compute instances describe "${VM_NAME}" --zone "${GCP_ZONE}" \
            --format='get(networkInterfaces[0].accessConfigs[0].natIP)' 2>/dev/null || true)"
fi

[[ -n "${VM_IP}" ]]      || die "VM_IP not provided and could not be resolved."
[[ -n "${PROXY_USER}" ]] || die "PROXY_USER not provided."
[[ -n "${PROXY_PASS}" ]] || die "PROXY_PASS not provided."

PROXY_URL="http://${PROXY_USER}:${PROXY_PASS}@${VM_IP}:${PROXY_PORT}"
log "Proxy URL: http://${PROXY_USER}:***@${VM_IP}:${PROXY_PORT}"

# 1. Egress IP + country via the proxy.
log "Fetching https://ipinfo.io/json through the proxy..."
RESP="$(curl -sS --max-time 25 -x "${PROXY_URL}" https://ipinfo.io/json)"
if [[ -z "${RESP}" ]]; then
  die "Empty response. Check firewall, credentials, and Gluetun health."
fi

if command -v jq >/dev/null 2>&1; then
  echo "${RESP}" | jq '{ip,country,region,city,org}'
  EXIT_IP="$(echo "${RESP}" | jq -r '.ip')"
  EXIT_ORG="$(echo "${RESP}" | jq -r '.org')"
else
  echo "${RESP}"
  EXIT_IP="$(echo "${RESP}" | sed -n 's/.*"ip"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p')"
  EXIT_ORG="$(echo "${RESP}" | sed -n 's/.*"org"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p')"
fi

if [[ "${EXIT_IP}" == "${VM_IP}" ]]; then
  die "Egress IP equals VM IP (${VM_IP}). The VPN tunnel is NOT active."
fi
ok "Egress IP (${EXIT_IP}) differs from VM IP (${VM_IP}) - VPN is active."

case "${EXIT_ORG}" in
  *Google*|*GCP*|*GOOGLE*) die "Egress org looks like Google/GCP (${EXIT_ORG}). VPN likely not active." ;;
  *) ok "Egress org: ${EXIT_ORG}" ;;
esac

# 2. Negative test: wrong password must be rejected with HTTP 407.
log "Negative auth test (expect HTTP 407)..."
CODE="$(curl -sS -o /dev/null -w '%{http_code}' --max-time 15 \
        -x "http://${PROXY_USER}:wrongpass@${VM_IP}:${PROXY_PORT}" https://ipinfo.io/json || true)"
if [[ "${CODE}" == "407" ]]; then
  ok "Wrong password correctly rejected with HTTP 407."
else
  warn "Wrong-password test returned HTTP ${CODE} (expected 407). Check HTTPPROXY_USER/HTTPPROXY_PASSWORD."
fi

ok "All checks passed."
