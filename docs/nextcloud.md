# Nextcloud

The file cloud: every user's files, the shares, the calendar and contacts, the
Deck boards and the Notes. It moves from Nextcloud All-in-One on Debian to the
native NixOS module, and its login moves from the retired LLDAP to Kanidm.

## What it replaced

CT 124, Debian, running Nextcloud AIO under Docker: the master container
managed Apache, PHP, PostgreSQL, Redis, imaginary and the push daemon as
separate containers. This is the baseline the data moved from.

| | |
| --- | --- |
| Resources | 2 cores, 4 GB |
| Root | 32 GB, 17 GB used (Docker images) |
| Data | 100 GB volume `data_ssd:vm-124-disk-0` at `/mnt/ncdata`, 1.1 GB used |
| Version | Nextcloud 32.0.8, PHP 8.3 |
| Database | PostgreSQL 17.9, 20 MB |
| Apps from the store | deck 1.16.4, notes 5.0.0, calendar 6.2.3, contacts 8.3.9, tasks 0.17.1 |
| Bundled apps it used | text, photos, twofactor_totp, user_ldap, notify_push |
| Identity | LDAP at `10.0.46.100:3890` (LLDAP, since deleted) |
| Name | `cloud.puccia.org` → `10.0.46.124:11000` from `hosts/caddy/routes.nix` |
| Backup | restic to the B2 bucket `puccia-nextcloud` (data, config and a database dump) |

## The identity

LLDAP is gone, and it was the only way in for the Nextcloud users: the internal
account ids Nextcloud gave them were the directory's UUIDs
(`83c1af61-...` was mattia), and those UUIDs name the directories under
`/mnt/ncdata` and appear throughout the database. Kanidm is the lab's
identity provider now, and Nextcloud logs in through OIDC (`user_oidc`),
with the account name as the Nextcloud user id. Kanidm returns
`preferred_username` as `name@id.puccia.org`, so `user_oidc.user_id_regexp`
strips the domain; `uniqueUid` is off (the app hashes the id by default, which
is what created a second, empty account at the first login attempt).

The two ids have to meet: the old accounts are renamed to the Kanidm names
before anyone logs in, so the OIDC login finds the account (soft
auto-provisioning adopts an existing user with the same id) and the files,
calendars and contacts come back with it.

Only mattia has real data. The other old accounts hold nothing but a skeleton:
2 file-cache entries, no calendar or contact objects.

| Old id (LLDAP UUID) | New id (Kanidm) | Data |
| --- | --- | --- |
| `83c1af61-7138-392e-8053-a3c85c12ea2c` | `mattia` | 959 MB, 2 calendars, 1 addressbook |
| `6f2994ce-755e-306c-9e89-3d92029fec2b` | `maurizio` | empty |
| `d6c352ba-ad2a-309a-a706-dbb372d959da` | `eleonora` | empty |
| `2a846cf2-fe30-3234-a8a1-70419a28b393` | `michele` | empty (the Kanidm person was removed afterwards) |
| `bf7c1c93-f089-3be3-a32c-e6df961cba59` | (LLDAP admin) | empty, left behind |
| `d36a4944-14ee-3135-ac72-b8e3ea1902c2` | (jelly_bind) | empty, left behind |

`jelly_bind_user` is a machine account, not a person: it has no Kanidm
identity and OIDC is an interactive flow. Its account stays in the database for
now; if Jellyfin still needs it, it becomes a local Nextcloud user with an app
password, otherwise it is deleted with the rest of the leftovers.

## The host

| | |
| --- | --- |
| Host | `nextcloud`, VMID 222, `10.0.46.222` |
| Resources | 2 cores, 3 GB, 16 GB root, a new 40 GB volume at `/mnt/ncdata` |
| Stack | `services.nextcloud`: nginx, php-fpm, PostgreSQL 17, Redis, imaginary and notify_push, all systemd units |
| Version | Nextcloud 35.0.3: 32 → 33 → 34 → 35, one deploy per major |
| Login | `user_oidc` with the Kanidm client `nextcloud`, uid = the bare account name |
| Data | the volume, set as `datadirectory` exactly as before (`/mnt/ncdata`) |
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

## How the data moved

The old container is untouched: its volume is copied and its database dumped
while it runs (a short maintenance mode before the final copy). The copy is
1.1 GB, a few minutes over the LAN.

1. Deploy the host first, while Caddy still points at CT 124:
   `nix run .#deploy -- nextcloud`. This creates CT 222, its volume and a
   fresh Nextcloud. The push setup fails until the cutover: expected.
2. On CT 124, stop writes:
   `docker exec -u www-data nextcloud-aio-nextcloud php occ maintenance:mode --on`.
3. Copy the data (from the Mac, streaming through it):
   `ssh root@10.0.46.124 'tar --numeric-owner -C /mnt/ncdata -cf - .' | ssh root@10.0.46.222 'tar --numeric-owner -C /mnt/ncdata -xf -'`.
   The numeric ids are the old container's (www-data); the `chown` below
   hands them to the new service.
4. Dump the database:
   `ssh root@10.0.46.124 'docker exec nextcloud-aio-database pg_dump -U nextcloud -Fc nextcloud_database' > /tmp/nextcloud-32.dump`.
   Keep maintenance mode on: the old instance must not change again.
5. On CT 222 (`ssh root@10.0.46.222`):

   ```
   systemctl stop phpfpm-nextcloud nextcloud-cron nextcloud-notify_push nextcloud-setup
   nextcloud-occ maintenance:mode --on

   # The dump replaces the empty instance the first boot created.
   runuser -u postgres -- dropdb --if-exists nextcloud
   runuser -u postgres -- createdb -O nextcloud nextcloud

   # Restored as the service's own role, not postgres: with --no-owner the
   # role that restores owns every table, and nextcloud must be the owner.
   runuser -u nextcloud -- pg_restore --no-owner --no-privileges \
     -d nextcloud < /root/nextcloud-32.dump

   # AIO's own app has no code here and no meaning outside Docker.
   runuser -u postgres -- psql -d nextcloud -c \
     "DELETE FROM oc_appconfig WHERE appid='nextcloud-aio';
      DELETE FROM oc_migrations WHERE app='nextcloud-aio';"

   chown -R nextcloud:nextcloud /mnt/ncdata
   ```

6. Rename the old ids (see below), then disable the LDAP backend and register
   the OIDC provider. The `postStart` of `nextcloud-setup` does the last
   two at every boot; after the restore, restart it by hand:

   ```
   systemctl restart nextcloud-setup
   nextcloud-occ app:list | grep -E 'user_ldap|user_oidc'
   nextcloud-occ user_oidc:provider
   ```

7. Deploy Kanidm (`nix run .#deploy -- kanidm`) so the `nextcloud` OAuth2
   client exists, then switch the proxy
   (`nix run .#deploy -- caddy`) and restart the push units:
   `systemctl restart nextcloud-notify_push_setup nextcloud-notify_push`.

## The rename

Run it with the Nextcloud services stopped, after the restore, before any OIDC
login: a login would create the new id and then the rename would collide with
it. The database is backed up by the dump taken in step 4.

```sql
DELETE FROM oc_ldap_user_mapping;
DELETE FROM oc_ldap_group_mapping;
DELETE FROM oc_ldap_group_membership;

DO $$
DECLARE m record; r record;
BEGIN
  FOR m IN SELECT * FROM (VALUES
    ('83c1af61-7138-392e-8053-a3c85c12ea2c', 'mattia'),
    ('6f2994ce-755e-306c-9e89-3d92029fec2b', 'maurizio'),
    ('d6c352ba-ad2a-309a-a706-dbb372d959da', 'eleonora'),
    ('2a846cf2-fe30-3234-a8a1-70419a28b393', 'michele')
  ) AS t(old, new)
  LOOP
    FOR r IN
      SELECT table_name, column_name FROM information_schema.columns
      WHERE table_schema = 'public'
        AND data_type IN ('character varying', 'text', 'character')
    LOOP
      EXECUTE format(
        'UPDATE %I SET %I = replace(%I::text, %L, %L) WHERE %I::text LIKE %L',
        r.table_name, r.column_name, r.column_name, m.old, m.new,
        r.column_name, '%' || m.old || '%');
    END LOOP;
  END LOOP;
END $$;
```

Every text column is searched, so storage ids (`home::<uid>`), DAV principals
(`principals/users/<uid>`), preferences, group memberships, shares, tokens
and the app tables (Deck, Notes, tasks' accounts) follow the same mapping.
Then the directories:

```
for u in 83c1af61-7138-392e-8053-a3c85c12ea2c:mattia \
         6f2994ce-755e-306c-9e89-3d92029fec2b:maurizio \
         d6c352ba-ad2a-309a-a706-dbb372d959da:eleonora \
         2a846cf2-fe30-3234-a8a1-70419a28b393:michele; do
  mv "/mnt/ncdata/${u%%:*}" "/mnt/ncdata/${u##*:}"
done
```

Finally set `version` back to the old instance's and let Nextcloud upgrade:

```
nextcloud-occ config:system:set version --value=32.0.8.2
nextcloud-occ upgrade
nextcloud-occ maintenance:mode --off
systemctl restart nextcloud-setup
nextcloud-occ status
systemctl start phpfpm-nextcloud nextcloud-cron
```

`occ upgrade` runs in maintenance mode; `nextcloud-setup` refuses to run there,
so it is restarted after, to re-enable the apps and trusted domains. The app
upgrades are part of it: the database carries the old versions of deck, notes,
calendar, contacts, tasks, user_ldap and notify_push, and the packages from
`extraApps` are the release's.

The first boot may have left an `appdata_<new instance id>` on the volume next
to the old one. It belongs to the instance the restore replaced: harmless, and
removed once the new one is verified (`ls /mnt/ncdata/appdata_*` shows both;
the restored database names the live one).

## Verify

- `curl -s https://cloud.puccia.org/status.php` reports `35.0.3` and
  `maintenance: false`;
- `nextcloud-occ status` is `installed: true`, `needsDbUpgrade: false`;
- `nextcloud-occ user:list` shows the renamed users, and
  `nextcloud-occ files:scan --all` ends with no missing files;
- `curl -sI -H 'Host: cloud.puccia.org' http://10.0.46.222/apps/user_oidc/login/1`
  redirects to `id.puccia.org` with `client_id=nextcloud` (1 is the provider id;
  the id is what the login URL carries, not the identifier);
- mattia logs in through Kanidm, sees the old files, calendars and contacts;
- TOTP still asks for the code;
- a preview of an image is generated (imaginary);
- the push indicator in the web UI is green (`nextcloud-occ notify_push:setup`).

## Rollback

The window is closed: CT 124 was destroyed after the new instance was verified.
Rolling back now means restoring: the B2 repository (data and database dump) or
the PBS snapshots of CT 222, then the reverse of the migration.

## Decommission

CT 124 was destroyed with its 100 GB volume (rootfs and mount point), and the
plaintext backup credentials that lived under `ansible/nextcloud/backup/` were
deleted: they are in `hosts/nextcloud/secrets.yaml` now. The space on
`data_ssd` is free; the new volume can be grown if wanted (`lvextend` +
`resize2fs`, then Proxmox sees the new size).

## Versions

Nextcloud moves one major at a time: the host went 32 → 33 → 34 → 35, one deploy
each, and the database dump taken before every step is on the container
(`/root/nextcloud-<version>-pre<next>.dump`). The current release is 35.0.3.

A future bump is the same operation: one major per deploy, `package` and the
`nextcloudXXPackages.apps` set changed together, wait for the automatic
`occ upgrade`, verify. Never two majors in one deploy.

## Secrets

`hosts/nextcloud/secrets.yaml` holds the values from the old installation
that the database depends on, the OIDC client secret, and the B2 credentials:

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

## Backup

The same B2 repository as before (`puccia-nextcloud`), so the snapshots stay in
one history. `services.restic.backups.nextcloud` dumps the PostgreSQL database
with `pg_dump -Fc` and saves the volume plus the dump; retention is 7 daily,
4 weekly, 6 monthly. The nightly PBS backup of CT 222 covers the database and
the config, and the data volume too (`backup = true`).

A restore is the reverse of the migration: deploy the host, stop the services,
`pg_restore` the dump, put the data back, `chown`, start. The repository is read
with the credentials in the secrets file:

```
export AWS_ACCESS_KEY_ID=$(sops -d --extract '["b2_key_id"]' hosts/nextcloud/secrets.yaml)
export AWS_SECRET_ACCESS_KEY=$(sops -d --extract '["b2_app_key"]' hosts/nextcloud/secrets.yaml)
export RESTIC_PASSWORD=$(sops -d --extract '["restic_password"]' hosts/nextcloud/secrets.yaml)
export RESTIC_REPOSITORY="s3:s3.eu-central-003.backblazeb2.com/puccia-nextcloud"
restic snapshots
```
