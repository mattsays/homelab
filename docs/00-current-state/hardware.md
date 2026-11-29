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
| RAM slots | 1 SODIMM slots | owner |
| Case fans / airflow | single small fan, mini-PC chassis | `verified` |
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
- Autonomy has never been measured; the owner's rough estimate is ~1 h
  `[to verify]`.

## Planned expansion (owner)

- 3 × 4 TB Seagate drives in a **Terramaster D4-320** USB DAS, to be purchased.
- **Placement decided by the owner on 2026-11-29: USB 3.x, 5 Gbps (USB 3.2
  Gen 1).** The DAS will not go on the 480 Mbps bus.

Implications worth recording now:

- **Controller topology** (measured): `Bus 002` is an xHCI root hub reporting
  10 Gbps with 4 ports; one is occupied by the SSD (`sdc`, negotiated 5 Gbps,
  UAS driver). `Bus 001` is the 480 Mbps side and carries the Seagate (`sdb`,
  `usb-storage`), the UPS and the Bluetooth radio.
- **Bus budget**: three HDDs at ~150-200 MB/s sequential each can exceed the
  ~450-500 MB/s usable on a 5 Gbps link when read in parallel. A single media
  stream needs 5-20 MB/s, so playback is not the constraint; concurrent
  full-speed reads (backup + playback + scrub) are.
- **The current media disk is already the bottleneck**: `sdb` sits on the
  480 Mbps bus (~40 MB/s ceiling). Moving it to a free USB 3 port costs nothing
  and does not depend on the DAS — it should be the first thing tried when the
  enclosure arrives.
- **Keep the enclosure in JBOD / SINGLE mode**: if the D4-320 exposes
  DIP-switch RAID modes, a hardware RAID volume hides the individual disks from
  SMART and from LVM/PBS. Each bay has to appear as its own block device.
- **SMART through the bridge is not a given**: `smartctl -d sat` works on some
  USB-SATA bridges and not on others. Verify per bridge; do not assume health
  monitoring will just work.
- **Power and thermals**: the D4-320 has its own PSU, so the mini PC's 12 V
  brick is unaffected. Three spinning disks add heat and noise, not load on the
  host supply.
- Three spinning disks on one USB bus under LVM is fine for archival media and
  less fine as a backing store for databases — relevant here because the only
  two critical datasets (photos, Nextcloud) currently live on `data_ssd`.

## Implications for the NixOS migration

1. **Every build will compete with 37 running services for 4 cores and 16 GB.**
   This node cannot be the build host; it can host the targets.
2. The 16 GB RAM with ~86 GB of committed container memory (5.7× overcommit) is
   already an overcommit bet. Adding a builder container here would make OOM
   kills a real risk to unrelated services.
3. Data lives on USB. Any migration that "just moves the container" must also
   move or remount the USB-backed volumes, and must not assume snapshot support
   (see `proxmox.md`).
