#!/usr/bin/env python3
"""Write cross-seed's settings, taking the indexers from Prowlarr as they are.

The Torznab feeds are addressed by the id Prowlarr assigned to each indexer, and
those ids are not something to guess or to hardcode: they change when an indexer
is recreated. Asking Prowlarr at start-up is the only answer that stays true.
"""

import argparse
import json
import os
import sys
import time
import urllib.error
import urllib.request


def call(url, key, path):
    request = urllib.request.Request(url.rstrip("/") + path)
    request.add_header("X-Api-Key", key)
    request.add_header("Accept", "application/json")
    with urllib.request.urlopen(request, timeout=30) as response:
        return json.loads(response.read() or b"null")


def read(path):
    with open(path) as handle:
        return handle.read().strip()


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--out", required=True)
    parser.add_argument("--prowlarr-url", required=True)
    parser.add_argument("--prowlarr-key-file", required=True)
    parser.add_argument("--sonarr-url", required=True)
    parser.add_argument("--sonarr-key-file", required=True)
    parser.add_argument("--radarr-url", required=True)
    parser.add_argument("--radarr-key-file", required=True)
    parser.add_argument("--api-key-file", required=True)
    args = parser.parse_args()

    prowlarr_key = read(args.prowlarr_key_file)

    for attempt in range(1, 61):
        try:
            indexers = call(args.prowlarr_url, prowlarr_key, "/api/v1/indexer")
            break
        except (urllib.error.URLError, ConnectionError, TimeoutError):
            if attempt == 60:
                print("Prowlarr did not answer", file=sys.stderr)
                sys.exit(1)
            time.sleep(2)

    enabled = [i["id"] for i in indexers if i.get("enable")]
    settings = {
        "apiKey": read(args.api_key_file),
        "sonarr": ["%s/?apikey=%s" % (args.sonarr_url, read(args.sonarr_key_file))],
        "radarr": ["%s/?apikey=%s" % (args.radarr_url, read(args.radarr_key_file))],
        "torznab": [
            "%s/%d/api?apikey=%s" % (args.prowlarr_url.rstrip("/"), indexer_id, prowlarr_key)
            for indexer_id in enabled
        ],
    }

    os.makedirs(os.path.dirname(args.out), exist_ok=True)
    with open(args.out, "w") as handle:
        json.dump(settings, handle, indent=2)
    os.chmod(args.out, 0o600)
    print("cross-seed settings: %d indexers" % len(enabled), flush=True)


if __name__ == "__main__":
    main()
