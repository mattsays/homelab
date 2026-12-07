#!/usr/bin/env python3
"""Give one *arr the download client it sends releases to.

The client is created from the application's own schema for that
implementation, so the fields it does not name keep the application's
defaults instead of being invented here.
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
    parser.add_argument("--name", required=True)
    parser.add_argument("--implementation", required=True)
    parser.add_argument("--host", required=True)
    parser.add_argument("--client-port", required=True, type=int)
    parser.add_argument("--set", action="append", default=[])
    args = parser.parse_args()

    base = "http://127.0.0.1:%d" % args.port
    with open(args.api_key_file) as handle:
        key = handle.read().strip()

    for attempt in range(1, 61):
        try:
            call(base, key, "GET", "/api/v3/system/status")
            break
        except (urllib.error.URLError, ConnectionError, TimeoutError):
            if attempt == 60:
                print("%s did not answer" % base, file=sys.stderr)
                sys.exit(1)
            time.sleep(2)

    schema = call(base, key, "GET", "/api/v3/downloadclient/schema")
    template = next(
        (s for s in schema if (s.get("implementation") or "").lower() == args.implementation.lower()),
        None,
    )
    if template is None:
        print("no %s in the schema of %s" % (args.implementation, base), file=sys.stderr)
        sys.exit(1)

    wanted = {"host": args.host, "port": args.client_port}
    for pair in args.set:
        key, _, value = pair.partition("=")
        if value.lower() in ("true", "false"):
            wanted[key] = value.lower() == "true"
        elif value.isdigit():
            wanted[key] = int(value)
        else:
            wanted[key] = value
    for field in template["fields"]:
        if field["name"] in wanted:
            field["value"] = wanted[field["name"]]

    template["name"] = args.name
    template["enable"] = True

    existing = next(
        (c for c in call(base, key, "GET", "/api/v3/downloadclient") if c.get("name") == args.name),
        None,
    )
    if existing is None:
        template.pop("id", None)
        call(base, key, "POST", "/api/v3/downloadclient", template)
        print("created %s on %s" % (args.name, base), flush=True)
    else:
        template["id"] = existing["id"]
        call(base, key, "PUT", "/api/v3/downloadclient/%d" % existing["id"], template)
        print("updated %s on %s" % (args.name, base), flush=True)


if __name__ == "__main__":
    main()
