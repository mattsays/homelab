# Proxmox

Measured on **2026-11-29**. Single node, no cluster.

## Version and base system

| Field | Value |
| --- | --- |
| `pve-manager` | 9.0.3 (`025864202ebb6109`) |
| `proxmox-ve` | 9.0.0 |
| Kernel | 6.14.8-2-pve |
| Base distro | Debian 13 (trixie) |
| Node name | `puccia` |
| Cluster | none |
| Uptime at measurement | ~26 days |

## Resources

| Resource | Total | Used | Note |
| --- | --- | --- | --- |
| CPU | 4 cores | ~0.15 load | shared by 36 containers |
| RAM | 15 GiB | 6.3 GiB | **86 GB committed** across containers (5.7×) |
| Swap | 16 GB | — | host swap LV |

The 5.7× memory overcommit is the defining characteristic of this host: it works
because containers are idle, and it fails the moment something actually builds or
loads. Any new workload on this node has to be treated as a risk to the others.

## Storage

| Name | Type | Backing device | Size | Used / free | Snapshot |
| --- | --- | --- | --- | --- | --- |
| `local` | dir | `sda` | 98.5 GB | 43.9 GB used, 50.2 GB free | n/a (files) |
| `local-lvm` | **lvmthin** | `sda` | 365.7 GB | 202.7 GB used, **163.1 GB free (55.4%)** | yes |
| `data_1tb` | lvm (thick) | `sdb` (USB 2.0 HDD) | 976.8 GB | 926.9 GB used, 47.5 GB free | **no** |
| `data_ssd` | lvm (thick) | `sdc` (USB 3.0 SSD) | 238.4 GB | 188.7 GB used, 58.4 GB free | **no** |
| `pbs` | pbs | Oracle VPS | 153.7 GB | 133.9 GB used, 11.9 GB free (87.1%) | n/a |

Consequences:

- **Only container root filesystems are snapshottable.** Every volume that holds
  real data (`/mnt/data`, `/mnt/cloud`, `/mnt/ncdata`, `/mnt/roms`) lives on a
  thick LVM VG and cannot be snapshotted by Proxmox. Pre-upgrade rollback for a
  stateful service covers the OS, not the data.
- The `pve` VG itself has only 8 GB unallocated; the thin pool is at 91%.

### Thin pool accounting: ~110 GB were hiding in it

`local-lvm` reported 91% full, but the guest filesystems inside those volumes
used far less. Deleting a file inside a container does not tell the thin pool to
release its blocks, so the pool keeps holding them forever:

| Container | Volume | Virtual | Mapped in pool | Used inside (`df`) |
| --- | --- | --- | --- | --- |
| 105 `media` | `vm-105-disk-0` | 80 GB | 99.95% (~80 GB) | 16.2 GB |
| 140 `openchamber` | `vm-140-disk-0` | 32 GB | 9.18% | 2.1 GB |
| 141 `tev1` | `vm-141-disk-0` | 24 GB | 94.21% (~22.6 GB) | 14.5 GB |
| 127 `romm` | `vm-127-disk-0` | 56 GB | 63.93% (~35.8 GB) | 28.0 GB |
| 124 `nextcloud` | `vm-124-disk-0` | 32 GB | 75.18% (~24.1 GB) | 17.4 GB |
| 122 `loki` | `vm-122-disk-0` | 16 GB | 96.78% (~15.5 GB) | 3.3 GB |

`pct fstrim` on every container on 2026-11-29 returned those blocks:

| | Before the trim | After |
| --- | --- | --- |
| Used | 333.4 GB (91.1%) | **202.7 GB (55.4%)** |
| Free | 32.4 GB | **163.1 GB** |

Two mount points refuse the discard — `/mnt/cloud` on the USB SSD and
`/mnt/data` on the USB HDD — because their USB bridges do not pass TRIM through.
That is expected and has nothing to do with the thin pool.

Practical note for the future: this is not a one-off. Every container that
deletes data will silently re-accumulate in the pool. A periodic `pct fstrim`
(or a "discard" mount option where supported) is the maintenance this host was
missing.

### Dead references cleaned on 2026-11-29

Before the cleanup, two containers referenced the `big_data` storage that had
already been removed from `storage.cfg`: CT 115 (`scrapy`) and CT 137
(`netboot`). Both were stopped and could never start again. Their root disks were
already unreferenced, so they were **destroyed** (~1.7 GB freed), and the dead
`unused0: big_data:...` lines on CT 119 and CT 124 were removed from their
configs.

### Cleanup results

| Date | Action | Freed |
| --- | --- | --- |
| 2026-11-29 | `vm-105-disk-2` removed (empty orphan, 1.25 TB virtual) | ~22 GB |
| 2026-11-29 | `vm-105-disk-1` removed (old `media` rootfs, 13 GB used) | ~13 GB |
| 2026-11-29 | CT 115 and CT 137 destroyed | ~1.7 GB |
| 2026-11-29 | `pct fstrim` on all containers | ~110 GB returned to the pool |

## Backup

| Field | Value |
| --- | --- |
| Datastore | `pbs` → `pvebackups.puccia.org:443`, datastore `Backups` |
| Where it runs | free-tier Oracle VPS, always on |
| Datastore size | 153.7 GB, 87.1% used, 11.9 GB free |
| Prune at datastore | **`keep-all=1`** — nothing is ever deleted |
| Job `Main` | daily 02:00, all containers, **except 105 and 115** (115 no longer exists; the stale exclusion is harmless) |
| Mode | snapshot (so: thin rootfs only) |
| Retention on job | `keep-last=3` |
| Second job | for CT 105 only, **disabled** |
| Notification | always, to the owner's mailbox |

Facts worth stating plainly:

- `keep-all=1` at datastore level means the job's `keep-last=3` cannot actually
  remove anything: the PBS instance will fill to 100% and then backups start
  failing. With 11.9 GB free this is imminent, not theoretical.
- **105 (`media`, 768 GB of media) is excluded.** The owner's reason: the backup
  used to hang. That data is protected differently (Backblaze).
- A PBS backup of a container with thick-LVM mount points does include those
  volumes, but the `snapshot` mode cannot snapshot them, so consistency depends
  on the app.
- **`/etc/pve` is not backed up anywhere.** On a single node that file system is
  the entire definition of 36 containers.

## Access and configuration

- SSH as `root` with the key `~/.ssh/puccia.key` only; no password login.
- PVE web UI behind Caddy with WebAuthn (`pve.puccia.org`).
- APT: `pve-no-subscription` on trixie, Debian trixie, `ceph-squid`
  no-subscription enabled, `pve-enterprise` present but `Enabled: false`, plus
  a few `.bak` leftovers that APT ignores.

## Templates

`/var/lib/vz/template/cache/`:

| Template | Date |
| --- | --- |
| `debian-12-standard_12.7-1_amd64.tar.zst` | 2024-09-11 |
| `debian-13-standard_13.1-2_amd64.tar.zst` | 2025-10-01 |
| `nixos-image-lxc-proxmox-25.05pre-git-x86_64-linux.tar.xz` | 2025-06-27 |

The NixOS template already exists from an earlier experiment: a 25.05
pre-release build. It is stale (pre-release, no 26.11 features) but it proves the
image was built once on this hardware.

## Risks

| Risk | Impact |
| --- | --- |
| Single SATA disk holds host, `local`, `local-lvm` | disk failure = everything, including `/etc/pve` |
| `/etc/pve` not backed up | catastrophic loss of all container definitions |
| PBS at 87% with `keep-all=1` | backups will start failing without warning |
| `local-lvm` fills up silently | was 91% on untrimmed blocks; now 55%, but nothing trims automatically |
| 86 GB memory committed on 15 GiB | an OOM kills unrelated services |
| Thick-LVM data volumes | no Proxmox snapshot for the stateful volumes |
| Dead storage references | resolved on 2026-11-29 (115/137 destroyed, `unused0` lines removed) |
