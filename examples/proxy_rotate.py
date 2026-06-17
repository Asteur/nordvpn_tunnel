"""Use the NordVPN HTTP proxy, rotate exit IP, use proxy again.

Set env vars (or edit below):
  VM_IP, PROXY_PORT, PROXY_USER, PROXY_PASS
  CONTROL_PORT, CONTROL_API_KEY
"""

import os
import time

import requests

VM_IP = os.environ.get("VM_IP", "YOUR_VM_EXTERNAL_IP")
PROXY_PORT = os.environ.get("PROXY_PORT", "51437")
PROXY_USER = os.environ["PROXY_USER"]
PROXY_PASS = os.environ["PROXY_PASS"]
CONTROL_PORT = os.environ.get("CONTROL_PORT", "8000")
CONTROL_API_KEY = os.environ["CONTROL_API_KEY"]

PROXIES = {
    "http": f"http://{PROXY_USER}:{PROXY_PASS}@{VM_IP}:{PROXY_PORT}",
    "https": f"http://{PROXY_USER}:{PROXY_PASS}@{VM_IP}:{PROXY_PORT}",
}
CTRL = f"http://{VM_IP}:{CONTROL_PORT}/v1/vpn/status"
HDR = {"X-API-Key": CONTROL_API_KEY, "Content-Type": "application/json"}


def fetch_ipinfo() -> dict:
    r = requests.get("https://ipinfo.io/json", proxies=PROXIES, timeout=20)
    r.raise_for_status()
    return r.json()


def rotate_exit_ip() -> None:
    requests.put(CTRL, json={"status": "stopped"}, headers=HDR, timeout=15).raise_for_status()
    requests.put(CTRL, json={"status": "running"}, headers=HDR, timeout=15).raise_for_status()
    time.sleep(8)


if __name__ == "__main__":
    print("1) Through proxy:")
    print(fetch_ipinfo())

    print("2) Rotating exit IP...")
    rotate_exit_ip()

    print("3) Through proxy again (new IP):")
    print(fetch_ipinfo())
