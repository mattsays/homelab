#!/usr/bin/env python3
"""Create the qui account and the qBittorrent instances that Nix declares.

qui keeps both in a SQLite database, not in config.toml, and it exposes an API
for both. This walks that API once per boot:

  * the local account, through POST /api/auth/setup, only while no user exists;
  * the instances, matched by name: POST to create, PUT to converge;
  * the Sonarr and Radarr integrations, matched by name and type.

The rules are the ones the prowlarr module uses: only declared fields are
compared, nothing is deleted, and a secret is already a value here because the
manifest is rendered by sops before this runs.
"""

import argparse
import http.cookies
import json
import sys
import time
import urllib.error
import urllib.request

# The session cookie is Secure and this connection is plain HTTP, so curl — and
# urllib — refuse to replay it. We keep it aside and send it by hand.
SESSION = {}


def log(msg):
    print("qui: " + msg, flush=True)


def die(msg):
    print("qui: " + msg, file=sys.stderr, flush=True)
    sys.exit(1)


def call(base, method, path, body=None, cookie=None, key=None):
    data = None if body is None else json.dumps(body).encode()
    request = urllib.request.Request(base + path, data=data, method=method)
    request.add_header("Content-Type", "application/json")
    request.add_header("Accept", "application/json")
    # qui answers 428 to a mutating request without a same-origin Origin: it is
    # the CSRF guard, and this client is the only browser it has.
    request.add_header("Origin", base)
    # qui refuses a mutating request from a session without this header
    # ("Missing X-Requested-With header", 403): it is how it tells a fetch from a
    # cross-site form post.
    request.add_header("X-Requested-With", "XMLHttpRequest")
    if key:
        request.add_header("X-API-Key", key)
    if cookie:
        request.add_header("Cookie", cookie)
    with urllib.request.urlopen(request, timeout=60) as response:
        raw = response.read()
        payload = json.loads(raw) if raw else None
        if cookie is None:
            for header in response.headers.get_all("Set-Cookie") or []:
                jar = http.cookies.SimpleCookie()
                jar.load(header)
                for name, morsel in jar.items():
                    SESSION[name] = morsel.value
        return payload


def session_cookie():
    return "; ".join("%s=%s" % (k, v) for k, v in SESSION.items())


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--manifest", required=True)
    parser.add_argument("--user", default="admin")
    parser.add_argument("--password-file")
    parser.add_argument("--api-key-file")
    args = parser.parse_args()

    with open(args.manifest) as handle:
        manifest = json.load(handle)

    base = manifest["url"].rstrip("/")

    # With OIDC enabled qui disables the local setup, so the only way in is a key
    # created once in the interface.
    api_key = None
    if args.api_key_file:
        with open(args.api_key_file) as handle:
            api_key = handle.read().strip()

    password = None
    if args.password_file:
        with open(args.password_file) as handle:
            password = handle.read().strip()

    ready = False
    for _ in range(60):
        try:
            call(base, "GET", "/api/auth/check-setup")
            ready = True
            break
        except (urllib.error.URLError, ConnectionError, TimeoutError):
            time.sleep(2)
    if not ready:
        die(f"{base} never answered")

    cookie = None
    if api_key is None:
        if password is None:
            die("neither an API key nor a password: nowhere to authenticate")
        if call(base, "GET", "/api/auth/check-setup").get("setupRequired"):
            call(base, "POST", "/api/auth/setup", {"username": args.user, "password": password})
            log(f"account {args.user} created")
        call(base, "POST", "/api/auth/login", {"username": args.user, "password": password})
        cookie = session_cookie()
        if not cookie:
            die("login refused: no session cookie")

    existing = call(base, "GET", "/api/instances", cookie=cookie, key=api_key) or []

    for declared in manifest["instances"]:
        name = declared["name"]
        wanted = {k: v for k, v in declared.items() if k != "name" and v is not None}
        current = next((e for e in existing if e.get("name") == name), None)
        # The write-only fields cannot be read back, so a declared secret always
        # triggers a write: that is how a rotated password converges.
        secret = any(k in wanted for k in ("password", "apiKey", "basicPassword"))

        if current is None:
            call(base, "POST", "/api/instances", dict(wanted, name=name), cookie=cookie, key=api_key)
            log(f"instance {name} created")
        elif secret or any(current.get(k) != v for k, v in wanted.items()):
            call(base, "PUT", "/api/instances/%s" % current["id"], dict(wanted, name=name), cookie=cookie, key=api_key)
            log(f"instance {name} updated")
        else:
            log(f"instance {name} unchanged")

    # The indexers, discovered from Prowlarr. qui asks Prowlarr for the list and
    # then keeps its own rows, so this creates the ones that are missing and
    # leaves the rest alone.
    source = manifest.get("source")
    if source:
        have = {i.get("name") for i in (call(base, "GET", "/api/torznab/indexers", cookie=cookie, key=api_key) or [])}
        discovered = call(
            base,
            "POST",
            "/api/torznab/indexers/discover",
            {"base_url": source["url"], "api_key": source["apiKey"]},
            cookie=cookie,
            key=api_key,
        ) or {}
        for indexer in discovered.get("indexers", []):
            name = indexer.get("name")
            if not name or name in have:
                continue
            call(
                base,
                "POST",
                "/api/torznab/indexers/",
                {
                    "name": name,
                    "base_url": source["url"],
                    "indexer_id": indexer.get("id"),
                    "api_key": source["apiKey"],
                    "backend": "prowlarr",
                    "enabled": True,
                    "capabilities": indexer.get("caps") or [],
                    "categories": indexer.get("categories") or [],
                },
                cookie=cookie,
                key=api_key,
            )
            log(f"indexer {name} discovered from Prowlarr")

    # The *arr side: matched by name and type, because the API refuses a second
    # instance with the same URL.
    existing = call(base, "GET", "/api/arr/instances", cookie=cookie, key=api_key) or []

    for declared in manifest.get("arr", []):
        name = declared["name"]
        wanted = {k: v for k, v in declared.items() if k != "name" and v is not None}
        current = next(
            (e for e in existing if e.get("name") == name and e.get("type") == wanted.get("type")),
            None,
        )
        # api_key is write-only: a declared key always converges by rewriting.
        secret = any(k in wanted for k in ("api_key", "basic_password"))

        if current is None:
            call(base, "POST", "/api/arr/instances", dict(wanted, name=name), cookie=cookie, key=api_key)
            log(f"arr {name} created")
        elif secret or any(current.get(k) != v for k, v in wanted.items()):
            call(base, "PUT", "/api/arr/instances/%s" % current["id"], dict(wanted, name=name), cookie=cookie, key=api_key)
            log(f"arr {name} updated")
        else:
            log(f"arr {name} unchanged")


if __name__ == "__main__":
    main()
