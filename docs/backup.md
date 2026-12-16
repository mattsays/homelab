# Backup and restore

## What is saved

| Service | What | Where | When |
| --- | --- | --- | --- |
| `vaultwarden` | consistent SQLite copy, `attachments/`, `sends/`, `rsa_key.pem` | `puccia-vaultwarden` on Backblaze B2 | daily at 00:00, retention 7d / 4w / 6m |
| `nextcloud` | the data volume and a `pg_dump` of the database | `puccia-nextcloud` on Backblaze B2 | daily, retention 7d / 4w / 6m |

Everything else is rebuilt by `nix run`: the containers are disposable, the
data above is not.

Nothing else needs saving — `beszel` history is not worth keeping, `caddy`
renews its certificates, `dns` and `ddns` are generated.

The containers themselves are covered by the nightly PBS backup, which saves
their root filesystem: that includes `/var/lib/homebox` (inventory and photos)
and `/var/lib/ntfy-sh` (users, tokens, topic permissions), so those two do not
need a restic repository of their own. RomM is the same: its PostgreSQL
cluster, saves and covers are on the root filesystem, while the 48 GB ROM
volume is `backup=false` and is not in the snapshot. Nextcloud also writes to
B2: its volume is in PBS, but the files are not rebuilt by `nix run`, and a
lost node would take the local copy with it. `vaultwarden` keeps its B2 copy because
it must survive the loss of the whole node, not just of a container.
`t3code` keeps its sessions, provider credentials and project checkouts on a
50 GB `local-lvm` volume that is deliberately `backup=false`: the container root
is in PBS, the volume is not. Provider credentials are restored from sops on an
empty volume; worktrees and pushed branches are rebuilt from git.

## How a backup is made

`services.restic.backups.vaultwarden` runs on the host with `backupPrepareCommand`:
before restic starts, it copies the live database with SQLite's own backup API
(`sqlite3 .backup`), so the archive is consistent while Vaultwarden keeps
serving. Attachments and the RSA key are read as they are.

## Restore

Two scenarios, same steps. The commands run **on the Mac**, which holds the sops
key and can reach B2.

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

**If the container was rebuilt**, run `nix run` first; the service comes up with
an empty database and the admin token already in place, then the steps above
replace it.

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

## If the Mac is gone too

The sops recovery key decrypts `secrets/hostkeys.yaml` and the service secrets,
so a new machine can rebuild the fleet and read the backup credentials. Without
that key, the encrypted repository on B2 stays unreadable.
