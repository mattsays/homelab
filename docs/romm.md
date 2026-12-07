# RomM

The game library, the metadata scraped for it and the saves uploaded from the
browser. It runs natively on NixOS, and it is the only service in the fleet
that changed database engine during its migration: the old container ran
MariaDB, the NixOS module runs PostgreSQL.

## What it replaced

CT 127, Debian 12, Docker Compose under `/opt/romm`: `rommapp/romm:5.0.0` and
`mariadb:latest`. The container was destroyed after the cutover; this is the
baseline the data moved from.

| | |
| --- | --- |
| Resources | 4 cores, 8 GB configured |
| Root | 56 GB (Docker images and the MariaDB volume) |
| Library | 100 GB volume `data_1tb:vm-127-disk-0`, mounted at `/mnt/roms`, 48 GB used |
| Content | 58 ROMs across 12 platforms, 458 platform definitions, 9 saves and 16 states, 286 MB of covers |
| Database | MariaDB 12.3, 2.4 MB, schema revision `0095_virtual_collections_source` |
| Identity | PocketID |
| Name | `romm.puccia.org` → `10.0.46.127:80` from `hosts/caddy/routes.nix` |
| Backup | database, assets and covers in the container's root filesystem (PBS); the ROM volume `backup=false` |

## The host

| | |
| --- | --- |
| Host | `romm`, VMID 240, `10.0.46.240` |
| Resources | 2 cores, 2 GB, 16 GB root, the same 100 GB volume |
| Stack | nixpkgs `services.romm`: gunicorn, the RQ worker, the RQ scheduler, the library watcher and nginx, plus PostgreSQL and Redis, all as systemd units |
| Library | the volume at `/mnt/roms`, bound to `/var/lib/romm/library` as the module documents |
| Everything else | `dataDir` stays `/var/lib/romm`: assets, covers, config, the database — on the root filesystem, where PBS covers it |
| Proxy | Caddy keeps the wildcard certificate and forwards to nginx on port 80 |
| Identity | Kanidm client `romm`; password login is disabled |
| Name | `romm.puccia.org` → `10.0.46.240:80` from `hosts/romm/routes.nix` |

Nothing runs inside the container but systemd units, and nothing is pulled from
a registry: the package, the database and the web server are the release's.

The paths are what made the move transparent. The module fixes the library at
`$dataDir/library`; the volume is attached at `/mnt/roms` and bound there, and
the old compose had the same volume mounted at `/mnt/roms` with
`/mnt/roms/library` as `/romm/library`. Every path the database stores
(`roms/gba`, and the assets' `users/<hex>/saves/...`) resolves unchanged. The
assets and covers keep their old layout under `/var/lib/romm`, so the files
copied out of the old container are used as they are.

## Why a rescan was not enough

A scan would have rediscovered the 58 ROMs, but it would not have rebuilt:

- the user: password hash, avatar, `ui_settings`, and the whole
  `ra_progression` JSON (a year of achievements);
- the ids: saves, states, devices and client tokens reference `roms.id` and
  `users.id`, and the assets directory is named after the user id
  (`users/557365723a32` is `User:2` in hex);
- the collection, the play timestamps, the five paired devices and the two
  client tokens.

## How the data moved

One-time work, done before CT 127 was stopped; the two helper scripts used for
it were removed once the cutover was verified.

1. `mariadb-dump` of the old database, read only.
2. The dump went into a **scratch** MariaDB on the new host. The old server is
   12.3, the scratch one the 11.4 that nixpkgs builds, so the dump needed two
   cosmetic fixes: duplicate foreign-key names (accepted by 12.3, refused by
   11.4) got a per-table prefix, and the views lost their `DEFINER`.
3. `romm-migrate` brought the scratch schema from `0095` to this release's head
   (`0153`) on MariaDB — the old database was never written to.
4. `romm-migrate` created the PostgreSQL schema, then a copy script walked
   RomM's own model metadata, copied every base table, skipped the views
   (`roms_metadata`, `virtual_collections`, `sibling_roms`), let PostgreSQL
   recompute its generated columns, turned off the release's triggers with
   `session_replication_role = replica`, and advanced every sequence past the
   copied ids. It audited the copy against the source: `users` 1, `roms` 58,
   `rom_files` 56, `platforms` 458, `saves` 9, `states` 16, `rom_user` 10,
   `devices` 5, `client_tokens` 2 — identical.
5. The saves and covers were copied to `/var/lib/romm/{assets,resources}`, the
   old `config.yml` (scan priorities) to `/var/lib/romm/config`.
6. The ROM volume was detached from CT 127 and re-attached to CT 240 in place —
   the datastore was at 96%, so it was moved, never copied.
7. `hosts/romm/routes.nix` took the name and `hosts/caddy/routes.nix` lost the
   legacy line, deployed together.

## Identity and access

The Kanidm client `romm` is declared in `hosts/kanidm/default.nix`; the
provisioning tool creates it at activation. The callback is
`https://romm.puccia.org/api/oauth/openid`, compared exactly, and the issuer is
`https://id.puccia.org/oauth2/openid/romm`.

The old account is adopted by email on the first login
(`mattia.sicoli@gmail.com`), keeping saves, progression and settings.
`OIDC_ALLOW_REGISTRATION` is off: adding a person is an invitation, a first
login does not create an account.

`DISABLE_USERPASS_LOGIN` is on, so Kanidm is the only way in. The password hash
is still in the database, but the login form does not offer it. The recovery,
if OIDC ever breaks, is the file: remove that line from
`hosts/romm/default.nix` and deploy.

## Verify

What the cutover was checked with:

- `curl -H 'Host: romm.puccia.org' http://10.0.46.240/api/heartbeat` answered
  with `VERSION 5.4.1`, `OIDC.ENABLED true`, `PROVIDER Kanidm` and
  `DISABLE_USERPASS_LOGIN true`;
- `https://romm.puccia.org/` served the frontend, and `/api/login/openid`
  redirected to `https://id.puccia.org/ui/oauth2` with `client_id=romm`, the
  exact redirect URI and PKCE `S256`;
- the same row counts as the old database, `search_titles` filled on every ROM,
  and the same 2 pre-existing `missing_from_fs` rows;
- the library showed 48 GB and 12 platform directories in
  `/var/lib/romm/library/roms`;
- `journalctl -u romm -u romm-worker -u romm-scheduler -u romm-watcher` was
  quiet, and a manual scan ended with the same 58 ROMs and no new "missing"
  badges.

## Secrets

`hosts/romm/secrets.yaml` holds one key, `env`: the complete environment file
systemd reads for the RomM units, encrypted for the Mac, the recovery key and
`host_240`. It contains

| Variable | What |
| --- | --- |
| `ROMM_AUTH_SECRET_KEY` | signs sessions and invite links; carried over from CT 127 so open sessions survive |
| `IGDB_CLIENT_ID`, `IGDB_CLIENT_SECRET` | IGDB metadata |
| `SCREENSCRAPER_USER`, `SCREENSCRAPER_PASSWORD` | ScreenScraper |
| `STEAMGRIDDB_API_KEY` | SteamGridDB artwork |
| `RETROACHIEVEMENTS_API_KEY` | RetroAchievements hashing and progression |
| `OIDC_CLIENT_SECRET` | the Kanidm client's basic secret; the same value lives in `hosts/kanidm/secrets.yaml` as `romm_oidc_secret` |

The database password is not there: the module's PostgreSQL is local and
authenticates the `romm` user over the unix socket.

The non-secret settings — the public URL, the secure cookie, the Kanidm issuer
and callback, the metadata providers the old compose enabled, and the login
restriction — are `extraEnvironment` entries. `services.romm` has no OIDC
option: RomM reads `OIDC_*` from the environment only, so the module's
`extraEnvironment` and `environmentFile` are the intended interface.

## Recovery

CT 127 is gone, so there is no old instance to fall back to. What exists:

- the database dump taken from it, at `/root/romm.sql` on CT 240;
- the nightly PBS backups of CT 240 (database, saves, covers) and, until they
  age out, the PBS backups of the old CT 127;
- `git revert` plus `nix run .#deploy -- romm` for anything in this repository.

A full restore of the old instance would mean restoring a CT 127 backup, but
the ROM volume now belongs to CT 240: stop 240, detach the volume, restore 127,
attach the volume to it. The data is the same, so this is a last resort, not a
routine rollback.

## Backup

The ROM volume is `backup=false` in Proxmox and is not in the PBS snapshot. The
PostgreSQL cluster, the saves and the covers live on the container's root
filesystem, so they travel with the nightly PBS backup of CT 240 — the same
split the old container had between its root disk and the ROM volume.
