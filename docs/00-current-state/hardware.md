# Hardware

Baseline of the physical machine, measured on **2026-11-29** from the Proxmox node
itself (read-only). Figures marked `[to verify]` cannot be observed from software
and need a physical check.

## Host

| Field | Value | Source |
| --- | --- | --- |
| Model | BMAX B4 Plus, mini PC | owner |
| Board | AMI / Intel, DMI strings left at `To be filled by O.E.M.` | `dmidecode` |
| BIOS | `V1.5_233`, released 2023-09-12 | `dmidecode` |
| CPU | Intel N100 (Alder Lake-N), 4 cores / 4 threads, max 3.4 GHz, 6 MiB L3 | `lscpu` |
| RAM | 16 GB DDR4-2667 SODIMM | `dmidecode` |
| RAM slots | 2 SODIMM slots, **1 free** | `dmidecode` |
| Case fans / airflow | single small fan, mini-PC chassis | `[to verify]` |
| Out-of-band management | Sipeed NanoKVM (IP-KVM over HDMI + USB) — no IPMI/BMC | owner |
| Location | home, same LAN as the FRITZ!Box | owner |

The DMI table advertises `Maximum Capacity: 64 GB`; Intel's official N100 spec is
16 GB. The machine already has 16 GB in slot A0 and slot B0 is empty, so a RAM
upgrade is physically possible but **not guaranteed to POST** — treat it as an
experiment, not a plan.

## CPU and thermal

- 4 physical cores, no SMT. This is the ceiling for everything: 37 containers,
  all builds, all I/O processing.
- Temperatures at idle ~60-61 °C on `TCPU` / `x86_pkg_temp`, 27 °C ambient
  sensor. mini-PC cooling is marginal: sustained compilation will sit in the
  80-90 °C range and clock down. Relevant because the migration introduces
  builds.

## Storage

| Device | Model | Bus | Role | Size | Free | Health |
| --- | --- | --- | --- | --- | --- | --- |
| `sda` | `UDSS UD2CS1HT100-512G` | SATA (internal) | VG `pve` → `local`, `local-lvm`, host root | 476.9 GB | 8.0 GB (VG) | PASSED, 16 625 h, 40 °C, 0 reallocated |
| `sdb` | Seagate `Expansion` | **USB 2.0 (480 Mbps)** | VG `data_1tb` → container mount points | 931.5 GB | 47.5 GB | SMART not passed through the bridge |
| `sdc` | SanDisk `SD8TN8U256G2000` | USB 3.0 (5 Gbps, UAS) | VG `data_ssd` → container mount points | 238.4 GB | 58.4 GB | PASSED |

Details that matter:

- **No NVMe controller exists on this board** (`lspci` shows only the SATA AHCI
  controller). Internal storage is SATA-only; whether the 512 GB disk sits in a
  2.5" bay or an M.2-SATA slot is `[to verify]` visually.
- **Both data VGs live on USB disks.** All media and photo data sits behind a USB
  bridge, not on the internal disk.
- **`sdb` negotiates USB 2.0** (`lsusb -t`: 480 M bus, `usb-storage` driver), so
  the ~768 GB media mount point is capped at roughly 35-40 MB/s sequential. The
  SSD (`sdc`) is on the 5 Gbps bus with UAS and is fine.
- `sda` has 16 625 power-on hours and ~687 GB of lifetime writes: healthy, not
  new.
- No redundancy anywhere: no RAID, no mirror, no ECC. Every LVM volume is a
  single point of failure.

## Power and UPS

- External 12 V brick; wattage rating not recorded `[to verify]`.
- UPS: **APC Back-UPS BX750M**, connected over USB HID (`051d:0002`), managed by
  **NUT** on the host (`ups.conf` → driver `usbhid-ups`, `port = auto`).
  `nut-server` and `nut-monitor` are both active.
- Autonomy has never been measured `[to verify]`.

## Planned expansion (owner)

- 3 × 4 TB Seagate drives in a **Terramaster D4-320** USB DAS, to be purchased.

Implications worth recording now:

- The DAS will share the same USB controller as the two existing disks. The
  current split is 1 × USB 2.0 + 1 × USB 3.0; putting the DAS on the USB 2.0 bus
  would cap it at ~40 MB/s.
- A USB DAS exposes no individual disk to SMART unless the bridge supports
  `-d sat` passthrough. Health monitoring for those drives has to be designed,
  not assumed.
- Three spinning disks on one USB bus under LVM is fine for archival media, less
  fine as a backing store for databases.

## Implications for the NixOS migration

1. **Every build will compete with 37 running services for 4 cores and 16 GB.**
   This node cannot be the build host; it can host the targets.
2. The 16 GB RAM with ~86 GB of committed container memory (5.7× overcommit) is
   already an overcommit bet. Adding a builder container here would make OOM
   kills a real risk to unrelated services.
3. Data lives on USB. Any migration that "just moves the container" must also
   move or remount the USB-backed volumes, and must not assume snapshot support
   (see `proxmox.md`).
