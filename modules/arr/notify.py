#!/usr/bin/env python3
"""Declare the *arr notifications that are a webhook.

The URL carries a token, so it is read from a file at run time and never ends up
in the store. Everything else — name, method, triggers — comes from the Nix
declaration.
"""

import argparse
import json
import sys
import urllib.error
import urllib.request


def call(base, key, path, method="GET", body=None):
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
    parser.add_argument("--url-file", required=True)
    parser.add_argument("--method", default="POST")
    parser.add_argument("--trigger", action="append", default=[])
    args = parser.parse_args()

    base = "http://127.0.0.1:%d/api/v3" % args.port
    with open(args.api_key_file) as handle:
        key = handle.read().strip()
    with open(args.url_file) as handle:
        url = handle.read().strip()

    schema = next(
        n for n in call(base, key, "/notification/schema") if n.get("implementation") == "Webhook"
    )
    body = {k: v for k, v in schema.items() if k != "id"}
    for field in body["fields"]:
        if field["name"] == "url":
            field["value"] = url
        elif field["name"] == "method":
            # The application models the method as a select with numeric values
            # (1 is POST), and rejects the string with a 500.
            options = field.get("selectOptions") or []
            match = next(
                (o for o in options if (o.get("name") or "").upper() == args.method.upper()),
                None,
            )
            if match:
                field["value"] = match["value"]

    body["name"] = args.name
    for trigger in args.trigger:
        body[trigger] = True

    existing = next(
        (n for n in call(base, key, "/notification") if n.get("name") == args.name), None
    )
    if existing:
        body["id"] = existing["id"]
        call(base, key, "/notification/%d" % existing["id"], "PUT", body)
        print("aggiornata %s" % args.name)
    else:
        call(base, key, "/notification", "POST", body)
        print("creata %s" % args.name)


if __name__ == "__main__":
    main()
