"""Pick a random NordVPN HTTPS proxy and print the egress IP.

Set NORDVPN_USER / NORDVPN_PASS to your NordVPN *service* credentials:
    Nord Account dashboard -> NordVPN -> "Set up NordVPN manually"
The account email/password will NOT work (you'll get HTTP 407).

Optional CLI usage examples:
    python nord_proxy.py
    python nord_proxy.py de
    python nord_proxy.py --country us
    python nord_proxy.py --country Germany
    python nord_proxy.py --no-test
    python nord_proxy.py --list-countries
"""

from __future__ import annotations

import argparse
import os
import random
import sys
from typing import Any
from urllib.parse import quote

import requests

API = "https://api.nordvpn.com/v1/servers"
PROXY_PORT = 89
MAX_ATTEMPTS = 5
REQUEST_TIMEOUT = 15
TEST_URL = "https://api.ipify.org"


def _extract_proxy_servers(raw_servers: list[dict[str, Any]]) -> list[dict[str, Any]]:
    servers: list[dict[str, Any]] = []
    for srv in raw_servers:
        if srv.get("status") != "online":
            continue

        host = None
        for tech in srv.get("technologies", []):
            if tech.get("identifier") != "proxy_ssl":
                continue
            for meta in tech.get("metadata", []):
                if meta.get("name") == "proxy_hostname":
                    host = meta.get("value")
                    break
            if host:
                break
        if not host:
            continue

        locations = srv.get("locations") or []
        country = ((locations[0] if locations else {}).get("country") or {})
        country_code = (country.get("code") or "").lower()
        country_name = country.get("name") or country_code.upper()
        load = srv.get("load")

        servers.append(
            {
                "host": host,
                "country_code": country_code,
                "country_name": country_name,
                "load": load if isinstance(load, (int, float)) else 9999,
            }
        )
    return servers


def fetch_proxy_servers(country: str | None = None) -> list[dict[str, Any]]:
    """Return online NordVPN proxy_ssl servers, optionally filtered by country."""
    response = requests.get(
        API,
        params={"filters[servers_technologies][identifier]": "proxy_ssl", "limit": 0},
        timeout=REQUEST_TIMEOUT,
    )
    response.raise_for_status()
    servers = _extract_proxy_servers(response.json())

    if not country:
        return servers

    wanted = country.strip().lower()
    return [
        srv
        for srv in servers
        if srv["country_code"] == wanted or srv["country_name"].lower() == wanted
    ]



def list_proxy_hosts(country: str | None = None) -> list[tuple[str, str]]:
    """Return [(proxy_hostname, country_code), ...] for online proxy_ssl servers."""
    return [(srv["host"], srv["country_code"]) for srv in fetch_proxy_servers(country)]



def pick_server(servers: list[dict[str, Any]]) -> dict[str, Any]:
    """Pick randomly from the lowest-load servers."""
    if not servers:
        raise RuntimeError("No online NordVPN proxies found.")

    ranked = sorted(servers, key=lambda s: (s.get("load", 9999), s.get("country_code", ""), s["host"]))
    sample_size = min(MAX_ATTEMPTS, len(ranked))
    return random.choice(ranked[:sample_size])



def build_proxy_dict(host: str, user: str, password: str, port: int = PROXY_PORT) -> dict[str, str]:
    auth = f"{quote(user, safe='')}:{quote(password, safe='')}"
    proxy_url = f"https://{auth}@{host}:{port}"
    return {"http": proxy_url, "https": proxy_url}



def connect(
    user: str,
    password: str,
    country: str | None = None,
    test_url: str = TEST_URL,
    do_test: bool = True,
) -> str:
    """Pick a random NordVPN HTTPS proxy and return the egress IP or proxy URL.

    Retries on flaky or connection-reset servers; raises immediately on auth failure.
    """
    servers = fetch_proxy_servers(country)
    if not servers:
        raise RuntimeError(f"No online NordVPN proxies found for country={country!r}")

    ranked = sorted(servers, key=lambda s: (s.get("load", 9999), s.get("country_code", ""), s["host"]))
    candidates = random.sample(ranked[: max(MAX_ATTEMPTS, 1)], min(MAX_ATTEMPTS, len(ranked[: max(MAX_ATTEMPTS, 1)])))
    last_err: Exception | None = None

    for attempt, server in enumerate(candidates, 1):
        host = server["host"]
        cc = server["country_code"].upper()
        proxies = build_proxy_dict(host, user, password)
        proxy_url = proxies["https"]
        print(f"[attempt {attempt}/{MAX_ATTEMPTS}] Trying {host} country={cc} ...")

        if not do_test:
            print(proxy_url)
            return proxy_url

        try:
            resp = requests.get(test_url, proxies=proxies, timeout=REQUEST_TIMEOUT)
        except requests.exceptions.ProxyError as e:
            if "407" in str(e):
                raise RuntimeError(
                    "HTTP 407 from NordVPN proxy — credentials rejected.\n"
                    "Make sure NORDVPN_USER / NORDVPN_PASS are your *service* credentials\n"
                    'from Nord Account -> NordVPN -> "Set up NordVPN manually",\n'
                    "NOT your account email/password."
                ) from e
            last_err = e
            print(f"  -> proxy error ({e.__class__.__name__}); retrying with another server")
            continue
        except requests.RequestException as e:
            last_err = e
            print(f"  -> {e.__class__.__name__}, retrying with another server")
            continue

        resp.raise_for_status()
        ip = resp.text.strip()
        print(f"  -> OK, public IP = {ip}")
        return ip

    raise RuntimeError(f"All {MAX_ATTEMPTS} attempts failed. Last error: {last_err}")



def _parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Pick a random NordVPN HTTPS proxy.")
    parser.add_argument("positional_country", nargs="?", help="Optional 2-letter country code or full country name.")
    parser.add_argument("--country", help="Country code or full country name.")
    parser.add_argument("--no-test", action="store_true", help="Print the proxy URL without making a test request.")
    parser.add_argument("--list-countries", action="store_true", help="List available country codes and names.")
    return parser.parse_args()



def main() -> int:
    args = _parse_args()
    country = args.country or args.positional_country

    if args.list_countries:
        servers = fetch_proxy_servers()
        countries = sorted({(srv["country_code"], srv["country_name"]) for srv in servers})
        for code, name in countries:
            print(f"{code}\t{name}")
        return 0

    try:
        user = os.environ["NORDVPN_USER"]
        password = os.environ["NORDVPN_PASS"]
    except KeyError as e:
        sys.exit(f"Missing env var {e}; set NORDVPN_USER and NORDVPN_PASS.")

    try:
        connect(user, password, country=country, do_test=not args.no_test)
    except RuntimeError as e:
        sys.exit(str(e))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
