# Nextcloud

The file cloud: every user's files, the shares, the calendar and contacts, the
Deck boards and the Notes. It runs natively on NixOS, and the login goes through
Kanidm over OIDC.

## The host

| | |
| --- | --- |
| Host | `nextcloud`, VMID 222, `10.0.46.222` |
| Resources | 2 cores, 3 GB, 16 GB root, a 40 GB volume at `/mnt/ncdata` |
| Stack | `services.nextcloud`: nginx, php-fpm, PostgreSQL, Redis, imaginary and notify_push, all systemd units |
| Version | Nextcloud 35.0.3 |
| Login | `user_oidc` with the Kanidm client `nextcloud`, uid = the bare account name |
| Data | the volume, set as `datadirectory` (`/mnt/ncdata`) |
| Config | `/var/lib/nextcloud` on the root filesystem, covered by PBS |
| Proxy | Caddy keeps the wildcard certificate and forwards to nginx on port 80 |
| Name | `cloud.puccia.org` → `10.0.46.222:80` from `hosts/nextcloud/routes.nix` |

Nothing runs inside but systemd units, and nothing is pulled from a registry:
the server, the apps, the database and the web server are the release's.

The data path is deliberate. Nextcloud stores storage ids as paths in
`oc_storages` (`local::/mnt/ncdata/` for the instance root, `home::<uid>` for
each user), so the volume stays at `/mnt/ncdata` and
`services.nextcloud.settings.datadirectory` points there, instead of the
module's default `/var/lib/nextcloud/data`.

`trusted_proxies` lists Caddy and the host itself. The second entry is for the
push daemon: it forwards the request over a unix socket and appends its own
address to `X-Forwarded-For`, and without it Nextcloud takes the daemon for the
client and `notify_push:setup` refuses to configure the push endpoint.

## Identity

Kanidm is the lab's identity provider. Nextcloud logs in through OIDC
(`user_oidc`) with the account name as the Nextcloud user id. Kanidm returns
`preferred_username` as `name@id.puccia.org`, so `user_oidc.user_id_regexp`
strips the domain; `uniqueUid` is off (the app hashes the id by default, which
creates a second, empty account on the first login attempt otherwise).

Soft auto-provisioning adopts an existing user with the same id, so the files,
calendars and contacts come back with the login.

## Verify

- `curl -s https://cloud.puccia.org/status.php` reports `35.0.3` and
  `maintenance: false`;
- `nextcloud-occ status` is `installed: true`, `needsDbUpgrade: false`;
- `nextcloud-occ user:list` shows the users, and
  `nextcloud-occ files:scan --all` ends with no missing files;
- `curl -sI -H 'Host: cloud.puccia.org' http://10.0.46.222/apps/user_oidc/login/1`
  redirects to `id.puccia.org` with `client_id=nextcloud` (1 is the provider id;
  the id is what the login URL carries, not the identifier);
- a login through Kanidm reaches the files, calendars and contacts;
- TOTP still asks for the code;
- a preview of an image is generated (imaginary);
- the push indicator in the web UI is green (`nextcloud-occ notify_push:setup`).

## Versions

Nextcloud moves one major at a time: one deploy per major, `package` and the
`nextcloudXXPackages.apps` set changed together, then wait for the automatic
`occ upgrade` and verify. Never two majors in one deploy.

## Secrets

`hosts/nextcloud/secrets.yaml` holds the values the database depends on, the
OIDC client secret, and the B2 credentials:

| Key | What |
| --- | --- |
| `nextcloud_secret` | encrypts stored credentials in the database |
| `nextcloud_instanceid` | the instance id the data directory's `appdata_<id>` refers to |
| `nextcloud_passwordsalt` | salts the local password hashes (`admin`) |
| `nextcloud_oidc_secret` | the Kanidm client secret, the same value in `hosts/kanidm/secrets.yaml` |
| `b2_key_id`, `b2_app_key` | Backblaze application key for the restic repository |
| `restic_password` | the repository's encryption password |

The database password is not there: PostgreSQL is local and authenticates the
`nextcloud` user over the unix socket.

## Backup and restore

`services.restic.backups.nextcloud` dumps the PostgreSQL database with
`pg_dump -Fc` and saves the volume plus the dump to the B2 repository
`puccia-nextcloud`; retention is 7 daily, 4 weekly, 6 monthly. The nightly PBS
backup of CT 222 covers the database, the config and the data volume
(`backup = true`).

To restore: deploy the host, stop the services, `pg_restore` the dump, put the
data back, `chown`, start. The repository is read with the credentials in the
secrets file:

```bash
export AWS_ACCESS_KEY_ID=$(sops -d --extract '["b2_key_id"]' hosts/nextcloud/secrets.yaml)
export AWS_SECRET_ACCESS_KEY=$(sops -d --extract '["b2_app_key"]' hosts/nextcloud/secrets.yaml)
export RESTIC_PASSWORD=$(sops -d --extract '["restic_password"]' hosts/nextcloud/secrets.yaml)
export RESTIC_REPOSITORY="s3:s3.eu-central-003.backblazeb2.com/puccia-nextcloud"
restic snapshots
```

PBS snapshots of CT 222 are the local alternative, and usually the faster one.
