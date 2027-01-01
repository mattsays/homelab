# Backup and restore

## What is saved

| Service | What | Where | When |
| --- | --- | --- | --- |
| `vaultwarden` | consistent SQLite copy, `attachments/`, `sends/`, `rsa_key.pem` | `puccia-vaultwarden` on Backblaze B2 | daily at 00:00, retention 7d / 4w / 6m |
| `nextcloud` | the data volume and a `pg_dump` of the database | `puccia-nextcloud` on Backblaze B2 | daily, retention 7d / 4w / 6m |
| `immich` | `pg_dump -Fc` and `/mnt/cloud/library` (excluding thumbs/encoded-video) | Backblaze B2 (`restic_repository` in `hosts/immich/secrets.yaml`) | daily at 03:00, weekly prune Sun 04:00 (8w / 12m) |
| `kanidm` | consistent SQLite copy of `kanidm.db` | `puccia-kanidm` on Backblaze B2 | daily at 02:30, retention 7d / 4w / 6m |
| `homebox` | consistent SQLite copy of `homebox.db`, `api-pepper-secret`, and item photos | `puccia-homebox` on Backblaze B2 | daily at 02:45, retention 7d / 4w / 6m |
| `romm` | `pg_dump -Fc`, saves (`assets/`), covers/metadata (`resources/`), and ROMarr config/backlog DB (`/var/lib/romarr`) — ROM library excluded | `puccia-romm` on Backblaze B2 | daily at 03:30, retention 7d / 4w / 6m |

Every backup unit sends a high-priority `ntfy` alert to `https://ntfy.puccia.org/backups` on failure (`backup-notify-failure@` in `modules/base.nix`).

Containers are rebuilt declaratively with `nix run .#infra-apply` (Proxmox) and
`colmena apply` on `builder` (`10.0.46.225`); the data above is not.

Nothing else needs saving — `beszel` history is not worth keeping, `caddy`
renews its certificates, and `dns`/`ddns` are generated.

## PBS vs. Backblaze B2

- **PBS (nightly root-filesystem snapshots)** covers the stateful containers
  for fast rollback (including `playarr`, `downloadarr`, `controllarr`,
  `couchdb`, `anki`, `chinese`, `wallos`, `ntfy`, `beszel`, `tailscale`,
  `exit`, and `pippoquorum`).
- **Excluded from PBS**:
  - Whole containers (`exclude` in `/etc/pve/jobs.cfg`): `builder` (`225`),
    `t3code` (`223`), `immich` (`219`, backed up to B2), `firefox` (`218`),
    `courses` (`224`), `peanut` (`217`), `mediarr` (`230`), `ddns` (`202`),
    `dns` (`204`), and `wireguard` (`221`).
  - Volumes (`backup = false`): RomM's 100 GB ROM volume, `t3code`'s 50 GB
    `local-lvm` volume, `immich`'s `/mnt/cloud` volume, and the media library
    and `playarr` scratch volumes (see [Media](media.md)).
- **Backblaze B2 (restic)** covers **`vaultwarden`**, **`nextcloud`**,
  **`immich`**, **`kanidm`**, **`homebox`**, and **`romm`** (DB dump, saves,
  covers/metadata, and ROMarr state) so their data survives losing the entire
  Proxmox node, not just a single container.

## How a backup is made

`services.restic.backups.vaultwarden` runs on the host with `backupPrepareCommand`:
before restic starts, it copies the live database with SQLite's own backup API
(`sqlite3 .backup`), so the archive is consistent while Vaultwarden keeps
serving. Attachments and the RSA key are read as they are.

## Restore Vaultwarden

Run these commands from a machine that holds the sops age key and can reach B2
(for example `builder` at `10.0.46.225`, or an admin workstation):

```bash
export AWS_ACCESS_KEY_ID=$(sops -d --extract '["b2_key_id"]' hosts/vaultwarden/secrets.yaml)
export AWS_SECRET_ACCESS_KEY=$(sops -d --extract '["b2_app_key"]' hosts/vaultwarden/secrets.yaml)
export RESTIC_PASSWORD=$(sops -d --extract '["restic_password"]' hosts/vaultwarden/secrets.yaml)
export RESTIC_REPOSITORY="s3:s3.eu-central-003.backblazeb2.com/puccia-vaultwarden"

restic snapshots                 # pick the id
restic restore <id> --target /tmp/vwrestore
```

Then put the data back:

```bash
ssh root@10.0.46.205 'systemctl stop vaultwarden; \
  rm -f /var/lib/vaultwarden/db.sqlite3-wal /var/lib/vaultwarden/db.sqlite3-shm'

scp /tmp/vwrestore/var/backup/vaultwarden/db.sqlite3 root@10.0.46.205:/var/lib/vaultwarden/db.sqlite3
scp -r /tmp/vwrestore/var/lib/vaultwarden/attachments \
       /tmp/vwrestore/var/lib/vaultwarden/sends \
       /tmp/vwrestore/var/lib/vaultwarden/rsa_key.pem \
       root@10.0.46.205:/var/lib/vaultwarden/

ssh root@10.0.46.205 'chown -R vaultwarden:vaultwarden /var/lib/vaultwarden; \
  systemctl start vaultwarden'
```

The `rm` of `-wal` and `-shm` is not optional: leaving them next to a restored
database lets SQLite replay an old journal over the new data.

**If the container was rebuilt**, run `nix run .#infra-apply` and then
`colmena apply --on vaultwarden` (on `builder`) first. The service comes up with
an empty database and the admin token already in place; the steps above replace
it.

## Verify the restore

```bash
sqlite3 /tmp/vwrestore/var/backup/vaultwarden/db.sqlite3 \
  "pragma integrity_check; select count(*) from users; select count(*) from ciphers;"
```

Expected: `ok`, `1`, and the number of entries the vault had.

Then log in at `https://vw.puccia.org` and open an entry.

## What a restore costs

Restoring an old snapshot returns the vault to that moment: everything added
after it is gone. Attachments deleted from the vault still exist in snapshots
until their retention expires.

## If the admin machine is gone too

The sops recovery key decrypts `secrets/hostkeys.yaml` and the service secrets,
so a new machine can rebuild the fleet and read the backup credentials. Without
that key, the encrypted repository on B2 stays unreadable.
