#!/usr/bin/env bash
# Provision a GCE VM and deploy the NordVPN HTTP proxy stack on it.
# Idempotent: safe to re-run; existing resources are reused and the container
# is recreated from the updated .env file.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
ENV_FILE="${SCRIPT_DIR}/deploy.env"

log()  { printf "\033[1;34m[deploy]\033[0m %s\n" "$*"; }
warn() { printf "\033[1;33m[deploy]\033[0m %s\n" "$*" >&2; }
die()  { printf "\033[1;31m[deploy]\033[0m %s\n" "$*" >&2; exit 1; }

# --- 1. Load and validate config ---------------------------------------------
if [[ ! -f "${ENV_FILE}" ]]; then
  die "Missing ${ENV_FILE}. Copy gcp/deploy.env.example to gcp/deploy.env and fill it in."
fi

# shellcheck disable=SC1090
set -a; source "${ENV_FILE}"; set +a

required_vars=(
  GCP_PROJECT GCP_REGION GCP_ZONE
  VM_NAME MACHINE_TYPE IMAGE_FAMILY IMAGE_PROJECT BOOT_DISK_SIZE_GB
  STATIC_IP PROXY_SOURCE_CIDR
  NORD_WG_KEY
  PROXY_USER PROXY_PASS PROXY_PORT
  CONTROL_API_KEY CONTROL_PORT CONTROL_SOURCE_CIDR
  SERVER_COUNTRIES TZ
)
for v in "${required_vars[@]}"; do
  if [[ -z "${!v:-}" ]]; then
    die "Variable ${v} is empty in ${ENV_FILE}"
  fi
done

command -v gcloud >/dev/null || die "gcloud CLI not found. Install: https://cloud.google.com/sdk/docs/install"

ADDRESS_NAME="${VM_NAME}-ip"
FW_PROXY_RULE="${VM_NAME}-allow-proxy"
FW_SSH_RULE="${VM_NAME}-allow-ssh"
FW_CONTROL_RULE="${VM_NAME}-allow-control"

if [[ "${CONTROL_API_KEY}" == "CHANGE_ME_long_random_key" ]]; then
  die "Set CONTROL_API_KEY in ${ENV_FILE} (docker run --rm qmcgaw/gluetun genkey)"
fi

log "Using project=${GCP_PROJECT} zone=${GCP_ZONE} vm=${VM_NAME}"
gcloud config set project "${GCP_PROJECT}" >/dev/null

# --- 2. Enable required APIs --------------------------------------------------
log "Ensuring required APIs are enabled..."
gcloud services enable compute.googleapis.com --quiet >/dev/null

# --- 3. Reserve static external IP (optional) --------------------------------
EXTERNAL_IP=""
if [[ "${STATIC_IP}" == "true" ]]; then
  if gcloud compute addresses describe "${ADDRESS_NAME}" --region "${GCP_REGION}" >/dev/null 2>&1; then
    log "Static IP ${ADDRESS_NAME} already exists."
  else
    log "Reserving static IP ${ADDRESS_NAME} in ${GCP_REGION}..."
    gcloud compute addresses create "${ADDRESS_NAME}" --region "${GCP_REGION}" --quiet
  fi
  EXTERNAL_IP="$(gcloud compute addresses describe "${ADDRESS_NAME}" --region "${GCP_REGION}" --format='value(address)')"
  log "Reserved external IP: ${EXTERNAL_IP}"
fi

# --- 4. Firewall rules --------------------------------------------------------
ensure_fw_rule() {
  local name="$1" port="$2" source="$3"
  if gcloud compute firewall-rules describe "${name}" >/dev/null 2>&1; then
    log "Firewall rule ${name} exists; updating source/port..."
    gcloud compute firewall-rules update "${name}" \
      --source-ranges="${source}" \
      --rules="tcp:${port}" >/dev/null
  else
    log "Creating firewall rule ${name} (tcp:${port} from ${source})..."
    gcloud compute firewall-rules create "${name}" \
      --direction=INGRESS \
      --action=ALLOW \
      --rules="tcp:${port}" \
      --source-ranges="${source}" \
      --target-tags="${VM_NAME}" >/dev/null
  fi
}

ensure_fw_rule "${FW_PROXY_RULE}" "${PROXY_PORT}" "${PROXY_SOURCE_CIDR}"
ensure_fw_rule "${FW_CONTROL_RULE}" "${CONTROL_PORT}" "${CONTROL_SOURCE_CIDR}"
ensure_fw_rule "${FW_SSH_RULE}" "22" "0.0.0.0/0"

# --- 5. Create VM -------------------------------------------------------------
CLOUD_INIT_FILE="${SCRIPT_DIR}/cloud-init.yaml"
[[ -f "${CLOUD_INIT_FILE}" ]] || die "Missing ${CLOUD_INIT_FILE}"

if gcloud compute instances describe "${VM_NAME}" --zone "${GCP_ZONE}" >/dev/null 2>&1; then
  log "VM ${VM_NAME} already exists; skipping create."
else
  log "Creating VM ${VM_NAME} (${MACHINE_TYPE}, ${IMAGE_FAMILY})..."
  ADDRESS_FLAG=()
  if [[ "${STATIC_IP}" == "true" ]]; then
    ADDRESS_FLAG=(--address "${EXTERNAL_IP}")
  fi

  gcloud compute instances create "${VM_NAME}" \
    --zone "${GCP_ZONE}" \
    --machine-type "${MACHINE_TYPE}" \
    --image-family "${IMAGE_FAMILY}" \
    --image-project "${IMAGE_PROJECT}" \
    --boot-disk-size "${BOOT_DISK_SIZE_GB}GB" \
    --tags "${VM_NAME}" \
    --metadata-from-file "user-data=${CLOUD_INIT_FILE}" \
    "${ADDRESS_FLAG[@]}" \
    --quiet >/dev/null
fi

# Resolve the public IP if no static was reserved.
if [[ -z "${EXTERNAL_IP}" ]]; then
  EXTERNAL_IP="$(gcloud compute instances describe "${VM_NAME}" --zone "${GCP_ZONE}" \
    --format='get(networkInterfaces[0].accessConfigs[0].natIP)')"
fi
log "VM external IP: ${EXTERNAL_IP}"

# --- 6. Wait for SSH + Docker (cloud-init) -----------------------------------
log "Waiting for SSH..."
for i in {1..30}; do
  if gcloud compute ssh "${VM_NAME}" --zone "${GCP_ZONE}" --command 'true' --quiet >/dev/null 2>&1; then
    break
  fi
  sleep 5
  [[ $i -eq 30 ]] && die "Timed out waiting for SSH to ${VM_NAME}"
done

log "Waiting for Docker to be installed by cloud-init (up to ~5 min)..."
for i in {1..60}; do
  if gcloud compute ssh "${VM_NAME}" --zone "${GCP_ZONE}" \
       --command 'test -f /var/log/cloud-init-nordproxy.done && docker --version && docker compose version' \
       --quiet >/dev/null 2>&1; then
    log "Docker is ready."
    break
  fi
  sleep 5
  [[ $i -eq 60 ]] && die "cloud-init did not finish installing Docker in time. SSH in and check /var/log/cloud-init-output.log"
done

# --- 7. Render docker/.env and upload stack ----------------------------------
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "${TMP_DIR}"' EXIT

cat >"${TMP_DIR}/.env" <<EOF
NORD_WG_KEY=${NORD_WG_KEY}
PROXY_USER=${PROXY_USER}
PROXY_PASS=${PROXY_PASS}
PROXY_PORT=${PROXY_PORT}
CONTROL_PORT=${CONTROL_PORT}
SERVER_COUNTRIES=${SERVER_COUNTRIES}
TZ=${TZ}
EOF

mkdir -p "${TMP_DIR}/auth"
cat >"${TMP_DIR}/auth/config.toml" <<EOF
[[roles]]
name = "rotate"
routes = ["PUT /v1/vpn/status", "GET /v1/publicip/ip"]
auth = "apikey"
apikey = "${CONTROL_API_KEY}"
EOF

log "Preparing /opt/nordproxy on VM..."
gcloud compute ssh "${VM_NAME}" --zone "${GCP_ZONE}" --quiet \
  --command 'sudo install -d -m 0755 /opt/nordproxy/auth && sudo chown -R $USER:$USER /opt/nordproxy' >/dev/null

log "Uploading docker-compose.yml, .env, auth, and helper scripts..."
gcloud compute scp --zone "${GCP_ZONE}" --quiet --recurse \
  "${REPO_ROOT}/docker/docker-compose.yml" \
  "${TMP_DIR}/.env" \
  "${TMP_DIR}/auth" \
  "${REPO_ROOT}/scripts/switch-country.sh" \
  "${REPO_ROOT}/scripts/rotate.sh" \
  "${VM_NAME}:/opt/nordproxy/"

gcloud compute ssh "${VM_NAME}" --zone "${GCP_ZONE}" --quiet \
  --command 'chmod 600 /opt/nordproxy/.env /opt/nordproxy/auth/config.toml && chmod +x /opt/nordproxy/switch-country.sh /opt/nordproxy/rotate.sh' >/dev/null

# --- 8. Bring up the stack ----------------------------------------------------
log "Pulling images and starting Gluetun..."
gcloud compute ssh "${VM_NAME}" --zone "${GCP_ZONE}" --quiet --command '
  set -euo pipefail
  cd /opt/nordproxy
  sudo docker compose pull
  sudo docker compose up -d --force-recreate
'

# --- 9. Wait for health and verify --------------------------------------------
log "Waiting for Gluetun to become healthy (up to ~3 min)..."
for i in {1..36}; do
  status="$(gcloud compute ssh "${VM_NAME}" --zone "${GCP_ZONE}" --quiet \
    --command 'sudo docker inspect -f "{{.State.Health.Status}}" gluetun 2>/dev/null || echo starting')"
  status="${status//$'\r'/}"
  if [[ "${status}" == "healthy" ]]; then
    log "Gluetun is healthy."
    break
  fi
  sleep 5
  [[ $i -eq 36 ]] && warn "Gluetun did not become healthy in time. Check logs with: gcloud compute ssh ${VM_NAME} --zone ${GCP_ZONE} --command 'sudo docker logs gluetun --tail 200'"
done

log "Verifying egress through the proxy from the VM itself..."
gcloud compute ssh "${VM_NAME}" --zone "${GCP_ZONE}" --quiet --command "
  set -e
  curl -sS --max-time 20 -x 'http://127.0.0.1:${PROXY_PORT}' \
    --proxy-user '${PROXY_USER}:${PROXY_PASS}' https://ipinfo.io/json | jq '{ip,country,org}' || true
" || warn "Self-test through proxy failed; check Gluetun logs."

cat <<EOF

============================================================
  NordVPN HTTP proxy is up.

  Proxy URL:
    http://${PROXY_USER}:${PROXY_PASS}@${EXTERNAL_IP}:${PROXY_PORT}

  Quick test from your machine:
    curl -x "http://${PROXY_USER}:${PROXY_PASS}@${EXTERNAL_IP}:${PROXY_PORT}" https://ipinfo.io/json

  Or with environment variables:
    export HTTP_PROXY="http://${PROXY_USER}:${PROXY_PASS}@${EXTERNAL_IP}:${PROXY_PORT}"
    export HTTPS_PROXY="\$HTTP_PROXY"

  Change country at runtime (no redeploy):
    gcloud compute ssh ${VM_NAME} --zone ${GCP_ZONE} \\
      --command 'sudo /opt/nordproxy/switch-country.sh "Germany"'

  Rotate exit IP (new Nord server, same country):
    ./scripts/rotate.sh

  Tear down:
    ./gcp/destroy.sh
============================================================
EOF
