# NordVPN random HTTPS proxy

Drop-in modern replacement for older examples that used the deprecated `https://api.nordvpn.com/server` endpoint.

This script:

- Calls the current NordVPN v1 API (`https://api.nordvpn.com/v1/servers`) with the `proxy_ssl` technology filter so the API returns only proxy-capable servers.
- Extracts the real `proxy_hostname` (for example `us8512.proxy.nordvpn.com`) from the technology metadata, not the VPN hostname.
- Connects to NordVPN's HTTPS proxy on port **89** (port 80 is plain HTTP).
- Picks randomly from the lowest-load servers to avoid slow nodes.
- Optionally filters by country.

## Setup

```bash
pip install -r requirements.txt
```

Get your **service credentials** from the NordVPN dashboard (`NordVPN` -> `Set up NordVPN manually`). They are **not** your account email/password.

```bash
export NORDVPN_USER='your-service-username'
export NORDVPN_PASS='your-service-password'
```

## Usage

```bash
# Random low-load proxy from anywhere, then print the egress IP.
python nord_proxy.py

# Restrict to a country (2-letter code or full name).
python nord_proxy.py --country us
python nord_proxy.py --country Germany

# Backward-compatible positional country argument.
python nord_proxy.py de

# Just print the proxy URL without making a test request.
python nord_proxy.py --no-test

# List available country codes.
python nord_proxy.py --list-countries
```

## Using the proxy from your own code

```python
from nord_proxy import build_proxy_dict, fetch_proxy_servers, pick_server
import os, requests

servers = fetch_proxy_servers()
server = pick_server(servers)
proxies = build_proxy_dict(server["host"], os.environ["NORDVPN_USER"], os.environ["NORDVPN_PASS"])

r = requests.get("https://api.ipify.org", proxies=proxies, timeout=15)
print(r.text)
```
