#!/usr/bin/env python3
"""Declare the root folders of an *arr, through its API.

A root folder is what makes a rebuild usable straight away: without it the
application has nowhere to put anything, and the first import lands in its own
filesystem. The API takes a path and nothing else, so this is the whole job.

The API key arrives either as a bare value from sops or as the application's
config.xml; both are accepted, and the file is only ever read.
"""

import argparse
import json
import re
import sys
import time
import urllib.error
import urllib.request


def log(app, msg):
    print(f"{app}: {msg}", flush=True)


def die(app, msg):
    print(f"{app}: {msg}", file=sys.stderr, flush=True)
    sys.exit(1)


def api_key(path):
    with open(path) as handle:
        content = handle.read()
    match = re.search(r"<ApiKey>([^<]+)</ApiKey>", content)
    return match.group(1) if match else content.strip()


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
    parser.add_argument("--app", required=True)
    parser.add_argument("--url", required=True)
    parser.add_argument("--api-key-file", required=True)
    parser.add_argument("--path", action="append", default=[])
    args = parser.parse_args()

    base = args.url.rstrip("/")
    key = api_key(args.api_key_file)

    existing = None
    for attempt in range(1, 61):
        try:
            existing = call(base, key, "GET", "/api/v3/rootfolder")
            break
        except (urllib.error.URLError, ConnectionError, TimeoutError) as error:
            if attempt == 60:
                die(args.app, f"{base} did not answer: {error}")
            time.sleep(2)
    if existing is None:
        die(args.app, "unreachable")

    known = {folder.get("path"): folder for folder in existing}

    for path in args.path:
        folder = known.get(path)
        if folder is None:
            call(base, key, "POST", "/api/v3/rootfolder", {"path": path})
            log(args.app, f"root folder {path} created")
        elif not folder.get("accessible", True):
            log(args.app, f"root folder {path} is there but NOT accessible")
        else:
            log(args.app, f"root folder {path} unchanged")

    # A root folder that already holds files is normal on a migration; the
    # unmapped list belongs in the log, not in a failure.
    for folder in call(base, key, "GET", "/api/v3/rootfolder"):
        for unmapped in folder.get("unmappedFolders") or []:
            log(args.app, f"unmapped in {folder.get('path')}: {unmapped.get('name')}")


if __name__ == "__main__":
    main()
