from json import loads
from urllib.request import urlopen
from random import choice
from time import sleep
import requests

from requests import get

NORDVPN_USER = "a"
NORDVPN_PASSWORD = "b"


def get_nord_vpn_proxies():
    return requests.get("https://api.nordvpn.com/v1/servers").json()


# with urlopen("https://api.nordvpn.com/server") as url:
#     data = loads(url.read().decode())

cleaned = [
    {
        'domain': item['domain'],
        'country': item['flag'].lower(),
        # 'features': item['features'],
    }
    for item in data
    if item['features']['proxy_ssl'] and item['features']['proxy']
]

# de = [
#     item
#     for item in cleaned
#     if item['country'] == 'de'
# ]

contries = set([
    item['country']
    for item in cleaned
])


def get_random_proxy() -> str:
    selected = choice(cleaned)['domain']
    server = f'username:password@{selected}:80'
    return {
        'http': f'http://{server}',
        'https': f'https://{server}',
    }


if __name__ == "__main__":
    print(contries)

    proxies = get_random_proxy()
    print(proxies)
    for _ in range(1):
        ip = get('http://api.ipify.org', proxies=proxies).text
        print('My public IP address is: {}'.format(ip))
        sleep(.5)