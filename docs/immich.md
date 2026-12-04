# Immich

The photo library. Unlike the other services it has state that cannot be
rebuilt: the media volume and the database.

## Where it lives

CT 219, NixOS, `services.immich`: the server, the machine learning worker, its
own PostgreSQL (with `pgvector` and `vectorchord`) and Redis.

| What | Where |
| --- | --- |
| Media | `/mnt/cloud/library` — a Proxmox mount point on `data_ssd` |
| Database | PostgreSQL on the container's system disk |
| Access | `photos.puccia.org` → `10.0.46.219:2283` via Caddy |

The mount point is declared in `topology.nix` with `backup = false`: the volume
is **out of PBS** on purpose. The container snapshot carries the system and the
live database only.

## Backup

Two jobs, both in `hosts/immich/default.nix`:

| When | What |
| --- | --- |
| every day 03:00 | `pg_dump -Fc` into `/mnt/cloud/library/database-backup/immich-database.dump`, then `restic backup` of the library |
| every Sunday 04:00 | `restic forget --keep-weekly 8 --keep-monthly 12 --prune` |

Restic writes to the same Backblaze bucket (S3 endpoint) the old container used,
with `--host immich` so the snapshots stay in the same retention group. Thumbs
and encoded videos are excluded: they are regenerated from the originals.

**Why the database is in the offsite backup.** Photos alone are not a library:
albums, faces, tags, users and the metadata that ties files to assets all live
in the database. The dump is about 103 MB against ~30 GB of media — 0.3% — and
without it a restore gives back files that Immich cannot index.

## Restore

```bash
# on a machine with the same B2 credentials
restic snapshots --host immich
restic restore latest --target /mnt/cloud --host immich
# then, on the new container:
runuser -u postgres -- pg_restore --no-owner --no-privileges \
  -d immich /mnt/cloud/library/database-backup/immich-database.dump
systemctl restart immich-server
```

## Cutover (one-off, from CT 119)

The volume can only be attached to one container, so the downtime starts when it
moves.

1. **Dump while 119 still runs** — `docker exec immich_postgres pg_dump -Fc
   --no-owner -U postgres immich > /tmp/immich.dump` and copy it off the
   volume.
2. **Stop 119** — `docker compose down` (or stop the four containers).
3. **Detach the volume** — `pct set 119 --delete mp1` (the volume itself
   survives).
4. **Apply** — the new CT 219 is created with the mount point attached; then
   `nix run .#deploy -- immich`.
5. **Restore** — wait for PostgreSQL, then
   `runuser -u postgres -- pg_restore --no-owner -d immich /tmp/immich.dump`,
   and `chown -R immich:immich /mnt/cloud/library`.
6. **Let Immich migrate** — 2.0.0 → 3.4.2 happens on first start of
   `immich-server`; watch `journalctl -u immich-server`.
7. **Verify** — assets count, thumbnails, a video, search, then switch the
   route with `nix run .#deploy -- caddy`.
8. **Rollback** — detach the mount point from 219, reattach it to 119, start the
   old stack, switch the route back.

Keep 119 stopped with its disks for a week after the cutover, then destroy it.

## Login

Authentication is **only through Kanidm** (`passwordLogin.enabled = false`). The
client is `immich` in the Kanidm provision, its issuer is
`https://id.puccia.org/oauth2/openid/immich`, and the callback is
`https://photos.puccia.org/auth/login`, compared exactly.

Kanidm signs ID tokens with **ES256**, which is not Immich's default: the setting
`oauth.signingAlgorithm` states it explicitly, otherwise the login fails after
the token exchange with `unexpected JWT "alg" header parameter`.

The account is adopted by email, so `mattia.sicoli@gmail.com` keeps the library
and its admin flag.

If the login breaks and there is no way in, the recovery runs on the container:

```bash
immich-admin enable-password-login   # password login back on
immich-admin reset-admin-password    # then set one
```

`immich-admin` lives in the immich package, so call it through the unit
environment if it is not in `PATH`.

## Why the admin flag is enforced by a unit

Immich has no group-to-role mapping: `isAdmin` is a column on the user row, and
an OIDC claim cannot set it. `immich-admin-grant.service` re-asserts it at every
boot with a single UPDATE, so a restored database cannot come back without an
administrator.
