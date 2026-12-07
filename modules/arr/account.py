#!/usr/bin/env python3
"""Give one *arr the account it authenticates with.

The login form appears for every address that is not loopback, so with no
account nobody can get in through the proxy. The settings live in the
application's database; config.xml is not read for them.
"""

import argparse
import json
import sys
import time
import urllib.error
import urllib.request


def call(base, key, method, path, body=None):
    data = None if body is None else json.dumps(body).encode()
    request = urllib.request.Request(base + path, data=data, method=method)
    request.add_header("X-Api-Key", key)
    request.add_header("Content-Type", "application/json")
    request.add_header("Accept", "application/json")
    with urllib.request.urlopen(request, timeout=60) as response:
        raw = response.read()
        return json.loads(raw) if raw else None


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--port", required=True, type=int)
    parser.add_argument("--api-key-file", required=True)
    parser.add_argument("--allowed-host", required=True)
    parser.add_argument("--user", required=True)
    parser.add_argument("--password-file", required=True)
    args = parser.parse_args()

    base = "http://127.0.0.1:%d" % args.port
    with open(args.api_key_file) as handle:
        key = handle.read().strip()
    with open(args.password_file) as handle:
        password = handle.read().strip()

    for attempt in range(1, 61):
        try:
            call(base, key, "GET", "/api/v3/system/status")
            break
        except (urllib.error.URLError, ConnectionError, TimeoutError):
            if attempt == 60:
                print("%s did not answer" % base, file=sys.stderr)
                sys.exit(1)
            time.sleep(2)

    body = dict(call(base, key, "GET", "/api/v3/config/host"))
    body.update(
        {
            "username": args.user,
            "password": password,
            "passwordConfirmation": password,
            # Required whenever authentication is not "enabled".
            "allowedHosts": "%s,10.0.46.232" % args.allowed_host,
        }
    )
    call(base, key, "PUT", "/api/v3/config/host", body)
    print("account %s on %s" % (args.user, base), flush=True)


if __name__ == "__main__":
    main()
