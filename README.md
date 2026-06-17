# NordVPN HTTP proxy on GCP

A scripted setup that turns one Google Cloud VM into a NordVPN-backed HTTP
proxy with **your own fixed username and password**. Clients connect to:

```
http://PROXY_USER:PROXY_PASS@<VM_EXTERNAL_IP>:PROXY_PORT
```

The default port in `gcp/deploy.env.example` is `48211` (a high random port,
to reduce drive-by scans on the usual 8080/3128/8443/8888). Change it to
whatever you like in `gcp/deploy.env`.

Under the hood, the VM runs [Gluetun](https://github.com/qdm12/gluetun) in
Docker. Gluetun establishes a full OpenVPN tunnel to NordVPN and exposes a
local HTTP proxy that requires Basic auth. You can pick (and change) the exit
country.

> Note: an older script at `nordvpn_proxy/` used Nord's shared `proxy_ssl`
> endpoints directly. That product/API has been unreliable, so this project
> runs a real VPN tunnel on a VM you control instead.

---

## Architecture

```
   Client (HTTP_PROXY env)         GCE VM (Ubuntu + Docker)        NordVPN exit
   ---------------- TCP PROXY_PORT ----------------------- OpenVPN UDP 1194 -----> Internet
        Basic auth                    Gluetun container                country-restricted
```

Two credential pairs, do not confuse them:

| Credential | Used for |
|------------|----------|
| **`NORD_WG_KEY`** (WireGuard private key) | Authenticates the VM to NordVPN |
| **`PROXY_USER` / `PROXY_PASS`** | Authenticates your clients to the proxy on the VM |

The VPN tunnel uses WireGuard (NordLynx) — faster and far lighter on CPU than
OpenVPN, which matters on small VMs. Nord does not show the WireGuard key in
the dashboard, so extract it one of these ways:

```bash
# Option 1: NordVPN Linux app (run on any Linux box / the VM)
sh <(curl -sSf https://downloads.nordcdn.com/apps/linux/install.sh)
nordvpn login
nordvpn set technology nordlynx
nordvpn connect
sudo wg show nordlynx private-key   # <- this is NORD_WG_KEY

# Option 2: token API (no app)
#   Generate an access token in the Nord dashboard (Manual setup), then:
curl -s -u "token:ACCESS_TOKEN" \
  https://api.nordvpn.com/v1/users/services/credentials \
  | jq -r '.nordlynx_private_key'
```

It is a base64 private key. It is **not** your Nord website email/password.

---

## Repo layout

```
.
|-- gcp/
|   |-- deploy.sh             # one-shot provisioning + deploy script (gcloud)
|   |-- destroy.sh            # tear everything down
|   |-- cloud-init.yaml       # installs Docker on the VM at first boot
|   |-- deploy.env.example    # copy to gcp/deploy.env and fill in (gitignored)
|-- docker/
|   |-- docker-compose.yml    # Gluetun service: NordVPN + HTTP proxy with auth
|   |-- .env.example          # mirror used by docker compose on the VM
|-- scripts/
|   |-- switch-country.sh     # runs on the VM: change country at runtime
|   |-- test-proxy.sh         # runs locally: verify proxy + exit country
|-- nordvpn_proxy/            # legacy script (Nord hosted proxy_ssl)
|-- README.md
```

---

## Prerequisites (on your local machine)

- A Google Cloud project with billing enabled.
- The `gcloud` CLI installed and logged in:
  ```bash
  gcloud auth login
  gcloud auth application-default login
  ```
- `curl` and (optionally) `jq` for the local test script.

Estimated cost: an `e2-small` Compute Engine VM + a few GB of egress is roughly
a few US dollars per month. A reserved static IP adds a small monthly charge
only when not attached.

---

## Step-by-step setup

### 1. Configure

```bash
cp gcp/deploy.env.example gcp/deploy.env
$EDITOR gcp/deploy.env
```

Fill in at minimum:

- `GCP_PROJECT`, `GCP_REGION`, `GCP_ZONE`
- `NORD_WG_KEY` (Nord WireGuard/NordLynx private key, see below)
- `PROXY_USER`, `PROXY_PASS` (your choice; clients will use these)
- `SERVER_COUNTRIES` (e.g. `Netherlands`, `Germany`, or `"United States,Canada"`)

The file is gitignored, so secrets stay local.

### 2. Deploy

```bash
./gcp/deploy.sh
```

The script will:

1. Enable the Compute Engine API.
2. Reserve a static external IP (if `STATIC_IP=true`).
3. Create firewall rules:
   - `tcp:${PROXY_PORT}` from `PROXY_SOURCE_CIDR` (default `0.0.0.0/0`)
   - `tcp:22` for SSH
4. Create the VM using `gcp/cloud-init.yaml`, which installs Docker.
5. Wait for SSH and Docker to be ready.
6. Upload `docker/docker-compose.yml`, a generated `.env`, and
   `scripts/switch-country.sh` to `/opt/nordproxy/`.
7. Run `docker compose up -d` on the VM.
8. Wait for the Gluetun healthcheck.
9. Print the proxy URL and a sample `curl` command.

The script is **idempotent**: re-running it updates the `.env` on the VM and
recreates the container without recreating the VM or IP.

### 3. Use the proxy

From any client on an allowed source IP:

```bash
export HTTP_PROXY="http://PROXY_USER:PROXY_PASS@VM_EXTERNAL_IP:48211"
export HTTPS_PROXY="$HTTP_PROXY"

curl https://ipinfo.io/json
```

Or one-shot:

```bash
curl -x "http://PROXY_USER:PROXY_PASS@VM_EXTERNAL_IP:48211" https://ipinfo.io/json
```

You should see an `ip` and `country` belonging to NordVPN, **not** Google.

### 4. Verify

```bash
./scripts/test-proxy.sh
```

If `gcp/deploy.env` is present it auto-loads `PROXY_USER`, `PROXY_PASS`,
`PROXY_PORT`, and looks up the VM IP via `gcloud`. The script:

- Fetches `https://ipinfo.io/json` through the proxy.
- Checks the egress IP is **not** the VM's IP and the org is **not** Google.
- Runs a negative test with a wrong password (expects HTTP 407).

---

## Changing the exit country

Two ways. Both use Gluetun's `SERVER_COUNTRIES` (comma-separated full country
names).

### a) At deploy time

Edit `gcp/deploy.env`:

```ini
SERVER_COUNTRIES="Germany"
```

Re-run `./gcp/deploy.sh` (idempotent; only the container is recreated).

### b) At runtime, no redeploy

```bash
gcloud compute ssh "$VM_NAME" --zone "$GCP_ZONE" \
  --command 'sudo /opt/nordproxy/switch-country.sh "United States,Canada"'
```

This rewrites `SERVER_COUNTRIES` in `/opt/nordproxy/.env`, recreates the
Gluetun container, waits for it to become healthy, and prints the new egress
IP/country.

The full list of supported country names is here:
<https://github.com/qdm12/gluetun-wiki/blob/main/setup/servers.md>

---

## Operations

### Tail Gluetun logs

```bash
gcloud compute ssh "$VM_NAME" --zone "$GCP_ZONE" \
  --command 'sudo docker logs gluetun --tail 200 -f'
```

### Rotate exit IP (same country, new Nord server)

Set `CONTROL_API_KEY` in `gcp/deploy.env`, then redeploy once:

```bash
./gcp/deploy.sh
```

Rotate from your machine:

```bash
./scripts/rotate.sh
```

From Python (see `examples/proxy_rotate.py`):

```bash
export VM_IP=... PROXY_USER=... PROXY_PASS=... CONTROL_API_KEY=...
pip install requests
python examples/proxy_rotate.py
```

### Rotate the proxy password

Edit `gcp/deploy.env` (`PROXY_PASS=...`) and re-run `./gcp/deploy.sh`.

### Rotate the Nord WireGuard key

Generate a new key (re-extract via the methods above), edit `NORD_WG_KEY` in
`gcp/deploy.env`, then `./gcp/deploy.sh`.

### Fallback to OpenVPN

If WireGuard ever misbehaves, you can switch back to OpenVPN by editing
`docker/docker-compose.yml`:

- Set `VPN_TYPE: openvpn`
- Replace `WIREGUARD_PRIVATE_KEY: ${NORD_WG_KEY}` with
  `OPENVPN_USER: ${NORD_USER}` and `OPENVPN_PASSWORD: ${NORD_PASS}`
- Add `NORD_USER` / `NORD_PASS` (Nord service credentials) back to
  `gcp/deploy.env` and to the `.env` heredoc in `gcp/deploy.sh`

then `./gcp/deploy.sh`.

### Bump the Gluetun image

Edit `image: qmcgaw/gluetun:v3.40` in `docker/docker-compose.yml` to a newer
tag from <https://hub.docker.com/r/qmcgaw/gluetun/tags>, then redeploy.

### Tear down

```bash
./gcp/destroy.sh
```

Deletes the VM, firewall rules, and (if reserved) the static IP.

---

## Security caveats

- **The proxy port is open to the internet** (per the chosen exposure model).
  Anyone who has `PROXY_USER` + `PROXY_PASS` can use your Nord bandwidth.
  Use a strong random password and rotate it.
- **Traffic between client and VM is plain HTTP with Basic auth.** For HTTPS
  targets the `CONNECT` flow keeps end-to-end TLS intact, but the
  `Proxy-Authorization` header itself travels in cleartext to the VM. On
  hostile networks, prefer wrapping the hop in an SSH tunnel:
  ```bash
  ssh -L 48211:127.0.0.1:48211 "$VM_USER@$VM_EXTERNAL_IP"
  # then use http://PROXY_USER:PROXY_PASS@127.0.0.1:48211 locally
  ```
- Tighten `PROXY_SOURCE_CIDR` in `gcp/deploy.env` to known IPs if you can.
- Review NordVPN's Terms of Service for permitted use (especially if you
  intend to share or commercially relay the proxy).

---

## Troubleshooting

| Symptom | Likely cause / fix |
|--------|--------------------|
| `HTTP 407` from proxy | Wrong `PROXY_USER`/`PROXY_PASS`. Fix in `gcp/deploy.env` and redeploy. |
| `Connection refused` on the proxy port | Firewall blocks your source IP, or Gluetun is unhealthy. Check `PROXY_SOURCE_CIDR` and `docker logs gluetun`. |
| Egress IP equals the VM IP | VPN tunnel is not up. Almost always a wrong/expired `NORD_WG_KEY`. Check `docker logs gluetun`. |
| `gluetun did not become healthy` | Read full logs: `gcloud compute ssh "$VM_NAME" --zone "$GCP_ZONE" --command 'sudo docker logs gluetun --tail 300'` |
| Country selection ignored | Check the country spelling against the Gluetun servers list (link above). Use full English names like `Germany`, not codes. |
