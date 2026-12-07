import json
import re
import sys

URL = re.compile(r"^wss?://[A-Za-z0-9.-]+(:[0-9]{1,5})?(/[A-Za-z0-9._~/-]*)?$")


def relay(data):
    item = data.get("relay") if isinstance(data, dict) else None
    if isinstance(item, dict):
        item = item.get("url")
    return item.strip() if isinstance(item, str) else ""


try:
    with open(sys.argv[1], encoding="utf-8") as fh:
        url = relay(json.load(fh))
except (OSError, ValueError, IndexError):
    url = ""
if URL.match(url):
    print(url)
