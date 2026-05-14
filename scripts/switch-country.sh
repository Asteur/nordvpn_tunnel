#!/usr/bin/env bash
# Change the NordVPN exit country at runtime on the VM.
# Usage:
#   sudo /opt/nordproxy/switch-country.sh "Germany"
#   sudo /opt/nordproxy/switch-country.sh "United States,Canada"
#
# Full list of country names:
#   https://github.com/qdm12/gluetun-wiki/blob/main/setup/servers.md

set -euo pipefail

STACK_DIR="${STACK_DIR:-/opt/nordproxy}"
ENV_FILE="${STACK_DIR}/.env"

log()  { printf "\033[1;34m[switch]\033[0m %s\n" "$*"; }
die()  { printf "\033[1;31m[switch]\033[0m %s\n" "$*" >&2; exit 1; }

if [[ $# -lt 1 ]]; then
  die "Usage: $0 <country>[,<country>...]"
fi

NEW_COUNTRIES="$1"

if [[ -z "${NEW_COUNTRIES// }" ]]; then
  die "Country list is empty."
fi

[[ -f "${ENV_FILE}" ]] || die "Missing ${ENV_FILE}"

log "Setting SERVER_COUNTRIES=${NEW_COUNTRIES}"
if grep -q '^SERVER_COUNTRIES=' "${ENV_FILE}"; then
  # Use a delimiter that won't appear in country names.
  sed -i "s|^SERVER_COUNTRIES=.*|SERVER_COUNTRIES=${NEW_COUNTRIES}|" "${ENV_FILE}"
else
  printf 'SERVER_COUNTRIES=%s\n' "${NEW_COUNTRIES}" >> "${ENV_FILE}"
fi

cd "${STACK_DIR}"
log "Recreating gluetun container..."
docker compose up -d --force-recreate gluetun

log "Waiting for healthcheck..."
for i in {1..36}; do
  status="$(docker inspect -f '{{.State.Health.Status}}' gluetun 2>/dev/null || echo starting)"
  if [[ "${status}" == "healthy" ]]; then
    log "gluetun is healthy."
    break
  fi
  sleep 5
  [[ $i -eq 36 ]] && die "gluetun did not become healthy. Inspect: docker logs gluetun --tail 200"
done

# Read proxy creds from the same .env so we don't need them on the CLI.
# shellcheck disable=SC1090
set -a; source "${ENV_FILE}"; set +a

log "Egress info via proxy:"
curl -sS --max-time 20 -x "http://${PROXY_USER}:${PROXY_PASS}@127.0.0.1:${PROXY_PORT:-48211}" https://ipinfo.io/json \
  | (command -v jq >/dev/null && jq '{ip,country,region,city,org}' || cat) \
  || die "Could not reach https://ipinfo.io through the proxy."
