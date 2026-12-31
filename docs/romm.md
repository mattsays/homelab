# RomM

The game library, the metadata scraped for it and the saves uploaded from the
browser. It runs natively on NixOS, with PostgreSQL.

## The host

| | |
| --- | --- |
| Host | `romm`, VMID 240, `10.0.46.240` |
| Resources | 2 cores, 2 GB, 16 GB root, a 100 GB library volume |
| Stack | nixpkgs `services.romm`: gunicorn, the RQ worker, the RQ scheduler, the library watcher and nginx, plus PostgreSQL and Redis, all as systemd units |
| Library | the volume at `/mnt/roms`, bound to `/var/lib/romm/library` as the module documents |
| Everything else | `dataDir` stays `/var/lib/romm`: assets, covers, config, the database — on the root filesystem, where PBS covers it |
| Proxy | Caddy keeps the wildcard certificate and forwards to nginx on port 80 |
| Identity | Kanidm client `romm`; password login is disabled |
| Name | `romm.puccia.org` → `10.0.46.240:80` from `hosts/romm/routes.nix` |

Nothing runs inside the container but systemd units, and nothing is pulled from
a registry: the package, the database and the web server are the release's.

The paths matter. The module fixes the library at `$dataDir/library`; the
volume is attached at `/mnt/roms` and bound there, and the library inside it is
`/mnt/roms/library`. Every path the database stores (`roms/gba`, and the
assets' `users/<hex>/saves/...`) resolves against that.

## Identity and access

The Kanidm client `romm` is declared in `hosts/kanidm/default.nix`; the
provisioning tool creates it at activation. The callback is
`https://romm.puccia.org/api/oauth/openid`, compared exactly, and the issuer is
`https://id.puccia.org/oauth2/openid/romm`.

`OIDC_ALLOW_REGISTRATION` is off: adding a person is an invitation, a first
login does not create an account. `DISABLE_USERPASS_LOGIN` is on, so Kanidm is
the only way in. The password hash is still in the database, but the login form
does not offer it. The recovery, if OIDC ever breaks, is the file: remove that
line from `hosts/romm/default.nix` and deploy.

## Verify

- `curl -H 'Host: romm.puccia.org' http://10.0.46.240/api/heartbeat` answers with
  the version, `OIDC.ENABLED true`, `PROVIDER Kanidm` and
  `DISABLE_USERPASS_LOGIN true`;
- `https://romm.puccia.org/` serves the frontend, and `/api/login/openid`
  redirects to `https://id.puccia.org/ui/oauth2` with `client_id=romm`, the
  exact redirect URI and PKCE `S256`;
- `journalctl -u romm -u romm-worker -u romm-scheduler -u romm-watcher` is
  quiet, and a manual scan ends with the same ROM count and no new "missing"
  badges.

## Secrets

`hosts/romm/secrets.yaml` holds one key, `env`: the complete environment file
systemd reads for the RomM units, encrypted for the Mac, the recovery key and
`host_240`. It contains

| Variable | What |
| --- | --- |
| `ROMM_AUTH_SECRET_KEY` | signs sessions and invite links |
| `IGDB_CLIENT_ID`, `IGDB_CLIENT_SECRET` | IGDB metadata |
| `SCREENSCRAPER_USER`, `SCREENSCRAPER_PASSWORD`, `SCREENSCRAPER_DEV_ID`, `SCREENSCRAPER_DEV_PASSWORD` | ScreenScraper (user account + RomM developer credentials from `rommapp/romm:latest`) |
| `STEAMGRIDDB_API_KEY` | SteamGridDB artwork |
| `RETROACHIEVEMENTS_API_KEY` | RetroAchievements hashing and progression |
| `OIDC_CLIENT_SECRET` | the Kanidm client's basic secret; the same value lives in `hosts/kanidm/secrets.yaml` as `romm_oidc_secret` |

The database password is not there: the module's PostgreSQL is local and
authenticates the `romm` user over the unix socket.

The non-secret settings — the public URL, the secure cookie, the Kanidm issuer
and callback, the metadata providers, and the login restriction — are
`extraEnvironment` entries. `services.romm` has no OIDC option: RomM reads
`OIDC_*` from the environment only, so the module's `extraEnvironment` and
`environmentFile` are the intended interface.

## Recovery

- the database dump taken from the previous instance, at `/root/romm.sql` on
  CT 240;
- the nightly PBS backups of CT 240 (database, saves, covers);
- `git revert` plus `nix run .#deploy -- romm` for anything in this repository.

A restore from PBS brings back the database, the saves and the covers together;
the library volume is attached to the container and is not part of the snapshot.

## Backup

The library volume is `backup=false` in Proxmox and is not in the PBS snapshot.
The PostgreSQL cluster, the saves and the covers live on the container's root
filesystem, so they travel with the nightly PBS backup of CT 240.
