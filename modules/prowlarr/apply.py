#!/usr/bin/env python3
"""Upsert the Prowlarr indexers and applications that Nix declares.

The application database is not declarable, so the only supported way in is the
API. Four rules make this safe to keep in git:

  * a resource is matched by name;
  * an existing resource is the starting point, and only the declared fields are
    compared and written — tags, appProfileId, priorities and anything else
    nobody declared survive the boot;
  * nothing is ever deleted.

The manifest is rendered by sops before this runs, so a secret is already a
value here and never a token: the key exists only in /run/secrets/rendered.
"""

import argparse
import json
import re
import sys
import time
import urllib.error
import urllib.request

# Both collections speak the same shape: a schema per implementation, a list of
# resources, a match by name.
COLLECTIONS = {
    "indexers": "/api/v1/indexer",
    "indexerProxies": "/api/v1/indexerproxy",
    "applications": "/api/v1/applications",
    "downloadClients": "/api/v1/downloadclient",
}


def log(msg):
    print("prowlarr: " + msg, flush=True)


def die(msg):
    print("prowlarr: " + msg, file=sys.stderr, flush=True)
    sys.exit(1)


def call(base, key, path, method="GET", body=None):
    data = None if body is None else json.dumps(body).encode()
    request = urllib.request.Request(base + path, data=data, method=method)
    request.add_header("X-Api-Key", key)
    request.add_header("Content-Type", "application/json")
    request.add_header("Accept", "application/json")
    with urllib.request.urlopen(request, timeout=60) as response:
        raw = response.read()
        return json.loads(raw) if raw else None


def api_key(config_xml):
    with open(config_xml) as handle:
        found = re.search(r"<ApiKey>([^<]+)</ApiKey>", handle.read())
    if not found:
        die(f"no ApiKey in {config_xml}")
    return found.group(1)


def coerce(current, wanted):
    """The declared value, typed like the schema's.

    The manifest is Nix, so every leaf is a string; the server validates the
    JSON types strictly and answers 500 to "false" where it wants false.
    """
    if isinstance(current, bool):
        if isinstance(wanted, bool):
            return wanted
        return str(wanted).strip().lower() in ("1", "true", "yes")
    if isinstance(current, int) and not isinstance(current, bool):
        try:
            return int(wanted)
        except (TypeError, ValueError):
            return wanted
    if isinstance(current, str) and isinstance(wanted, bool):
        return str(wanted).lower()
    if isinstance(current, str) and isinstance(wanted, int):
        return str(wanted)
    return wanted


def same_fields(existing, declared):
    """True when every declared field already carries this value."""
    for name, wanted in declared.items():
        current = next(
            (f.get("value") for f in existing.get("fields", []) if f.get("name") == name),
            object(),
        )
        if isinstance(current, (dict, list)):
            if json.dumps(current, sort_keys=True) != json.dumps(wanted, sort_keys=True):
                return False
        elif coerce(current, wanted) != current:
            return False
    return True


def build(schemas, declared, current):
    """The body to send: the existing resource, or the schema when it is new."""
    if current is not None:
        resource = json.loads(json.dumps(current))
    else:
        sort_name = declared.get("sortName")
        implementation = declared.get("implementation")

        if sort_name:
            # Every Cardigann definition shares implementation = "Cardigann":
            # only the sort name identifies one.
            base = next((s for s in schemas if s.get("sortName") == sort_name), None)
            if base is None:
                known = sorted(s.get("sortName") or "" for s in schemas)
                near = [k for k in known if k and sort_name.split("-")[0] in k][:8]
                die(
                    "no definition with sortName %r; %d schemas loaded%s"
                    % (
                        sort_name,
                        len(known),
                        ", similar: " + ", ".join(near) if near else "",
                    )
                )
        elif implementation:
            base = next((s for s in schemas if s.get("implementation") == implementation), None)
            if base is None:
                die("no schema for implementation %s" % implementation)
        else:
            die("this resource declares neither sortName nor implementation")

        resource = json.loads(json.dumps(base))

    resource.pop("id", None)
    resource["name"] = declared["name"]

    for key, value in declared.get("settings", {}).items():
        resource[key] = value

    fields = declared.get("fields", {})
    known = {f["name"] for f in resource.get("fields", [])}
    for name in fields:
        if name not in known:
            die(
                "field %s does not exist in the %s schema; available: %s"
                % (name, implementation, ", ".join(sorted(known)))
            )
    for field in resource.get("fields", []):
        if field["name"] in fields:
            # A schema field may have no value yet: coerce treats None as "no
            # type hint" and hands the declared value through.
            field["value"] = coerce(field.get("value"), fields[field["name"]])

    return resource


def tag_ids(base, key, labels):
    """Label -> id, creating the tag when it is missing.

    A resource carries tag *ids*; a manifest written in Nix naturally carries
    labels. The proxy attaches to an indexer by sharing a tag, so this is how
    "use FlareSolverr for this indexer" is said.
    """
    known = {t["label"]: t["id"] for t in call(base, key, "/api/v1/tag")}
    ids = []
    for label in labels:
        if label not in known:
            created = call(base, key, "/api/v1/tag", "POST", {"label": label})
            known[label] = created["id"]
        ids.append(known[label])
    return ids


def app_profile_id(base, key):
    """The first application profile, which a new indexer must carry.

    Prowlarr validates it as greater than zero, and the id is a row id of *this*
    database — so it is read here and not written in git.
    """
    profiles = call(base, key, "/api/v1/appprofile")
    return profiles[0]["id"] if profiles else None


def apply(base, key, kind, path, declared_items):
    schemas = call(base, key, path + "/schema")
    existing = call(base, key, path)

    for declared in declared_items:
        name = declared["name"]
        current = next((e for e in existing if e.get("name") == name), None)
        body = build(schemas, declared, current)

        tags = declared.get("settings", {}).get("tags")
        if tags and all(isinstance(t, str) for t in tags):
            body["tags"] = tag_ids(base, key, tags)

        if current is None:
            if kind == "indexers" and not body.get("appProfileId"):
                profile = app_profile_id(base, key)
                if profile is not None:
                    body["appProfileId"] = profile

            if kind == "indexers":
                # An indexer behind Cloudflare fails its own test at creation
                # time and Prowlarr refuses to save it. Creating it disabled
                # skips the test; the PUT that follows, with forceSave, writes
                # the declared values and enables it. A fresh container then
                # needs nobody's help.
                created = call(base, key, path, "POST", dict(body, enable=False))
                merged = dict(created or {})
                merged.update(body)
                call(
                    base,
                    key,
                    "%s/%s?forceSave=true" % (path, created["id"]),
                    "PUT",
                    merged,
                )
                log(f"created {kind} {name} (disabled, then enabled past the test)")
            else:
                call(base, key, path, "POST", body)
                log(f"created {kind} {name}")
        elif (
            current.get("implementation") == body["implementation"]
            and same_fields(current, declared.get("fields", {}))
            and all(current.get(k) == v for k, v in declared.get("settings", {}).items())
        ):
            log(f"unchanged {kind} {name}")
        else:
            body["id"] = current["id"]
            call(base, key, path, "PUT", body)
            log(f"updated {kind} {name}")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--manifest", required=True)
    parser.add_argument(
        "--indexers",
        help="JSON file with the indexer list, read at activation (sops); it "
        "replaces the indexers in the manifest",
    )
    parser.add_argument("--config-xml", required=True)
    args = parser.parse_args()

    with open(args.manifest) as handle:
        manifest = json.load(handle)
    if args.indexers:
        with open(args.indexers) as handle:
            manifest["indexers"] = json.load(handle)

    base = manifest["url"].rstrip("/")
    retries = manifest.get("retries", 60)
    delay = manifest.get("delay", 2)

    for attempt in range(1, retries + 1):
        try:
            key = api_key(args.config_xml)
            # Database-backed settings: Prowlarr ignores config.xml for these,
            # and a wrong one is invisible until somebody tries to log in.
            if manifest.get("hostConfig"):
                current = call(base, key, "/api/v1/config/host")
                wanted = {k: v for k, v in manifest["hostConfig"].items() if v is not None}
                if any(current.get(k) != v for k, v in wanted.items()):
                    merged = dict(current)
                    merged.update(wanted)
                    call(base, key, "/api/v1/config/host", method="PUT", body=merged)
                    log("host config applied: " + ", ".join(sorted(wanted)))
            for kind, path in COLLECTIONS.items():
                if manifest.get(kind):
                    apply(base, key, kind, path, manifest[kind])
            return
        # A 4xx is an answer, not a server that is still starting: the body is
        # the only thing that says what the payload got wrong, so it must not be
        # retried away.
        except urllib.error.HTTPError as error:
            if error.code < 500:
                die(f"{error.code} on {error.url}: {error.read().decode(errors='replace')}")
            # A 500 during startup is expected; a 500 that persists is not, and
            # its body is the only thing that says which field the server could
            # not read. Show it the first time instead of only the status code.
            if attempt == 1:
                log(f"{error.code} on {error.url}: {error.read().decode(errors='replace')[:600]}")
            if attempt == retries:
                die(f"{base} did not answer after {retries} attempts: {error}")
            log(f"{base} not ready ({error}); retrying in {delay}s")
            time.sleep(delay)
        except (urllib.error.URLError, ConnectionError, TimeoutError) as error:
            if attempt == retries:
                die(f"{base} did not answer after {retries} attempts: {error}")
            log(f"{base} not ready ({error}); retrying in {delay}s")
            time.sleep(delay)
        except ValueError as error:
            if attempt == retries:
                die(f"{args.config_xml}: {error}")
            log(f"{error}; retrying in {delay}s")
            time.sleep(delay)


if __name__ == "__main__":
    main()
