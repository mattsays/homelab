# UPS and NUT

The UPS (APC Back-UPS BX750M) is on USB on the Proxmox node, and NUT runs
**there**, not in a container. The driver owns the device, and `SHUTDOWNCMD` is
what powers the node off: a container failure there would mean a node that does
not shut down. This is the one service of the lab outside the fleet.

## What runs where

| Piece | Where |
| --- | --- |
| `nut-driver@apc` (usbhid-ups) | node |
| `nut-server` (upsd, `:3493`) | node |
| `nut-monitor` (upsmon) | node |
| `upssched` and `upssched-cmd` | node |
| `proxmox-ups-shutdown.sh` | node, `/usr/local/bin` |
| PeaNUT (dashboard) | CT 217, `nut.puccia.org` |

## The files

`nut/` mirrors `/etc/nut` plus the shutdown script. Two files carry the admin
password and are stored with `CHANGEME`:

- `upsd.users` — the account upsd accepts: `[admin]`, `actions = SET`,
  `instcmds = ALL`;
- `upsmon.conf` — `MONITOR apc@localhost 1 admin CHANGEME master`.

The real password is `admin_password` in `secrets/nut.yaml`, encrypted with
sops.

## Installing or updating

Run from `/root/homelab` on `builder` (or any checkout with SSH and the sops
age key):

```bash
./scripts/setup-proxmox-node.sh nut
```

The script decrypts `admin_password` from `secrets/nut.yaml`, substitutes
`CHANGEME` into `upsd.users` and `upsmon.conf` in a temporary directory, copies
the files one by one to `/etc/nut/` and `/usr/local/bin/`, fixes ownership and
permissions, and enables/restarts the NUT services. Run it without arguments
to configure both NUT and the `scrutiny` collector.

## Services and checks

```bash
systemctl enable --now nut-driver@apc.service nut-server.service nut-monitor.service
upsc apc@localhost ups.status      # OL on line, OB on battery, LB low battery
upsc apc@localhost                 # everything the UPS reports
systemctl is-active nut-driver@apc.service nut-server.service nut-monitor.service
```

## Events

`upssched.conf` turns raw UPS events into timers: on battery for 30 s notifies,
a return within 30 s cancels and confirms, low battery waits 15 s before the
shutdown, a communication failure waits 60 s. `upssched-cmd` sends the
notifications to `https://ntfy.puccia.org/ups` and logs to
`/var/log/nut-events.log`.

## The shutdown

On low battery, `upsmon` runs `proxmox-ups-shutdown.sh`, which stops every VM
(`qm shutdown --timeout 60`), every container (`pct shutdown --timeout 60`),
waits 90 seconds for them, then powers the node off. The wait is what gives the
guests time to flush; shortening it is what turns a power event into a corrupted
filesystem.

## PeaNUT

CT 217 serves the dashboard at `nut.puccia.org` and reads `upsd` on
`10.0.46.1:3493`. The list of NUT servers is kept in the browser, so a fresh
browser needs it added once.
