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
| `ups-battery-test.sh` | node, `/usr/local/bin` (cron: monthly 1st 03:00) |
| PeaNUT (dashboard) | CT 217, `nut.puccia.org` |

## The files

`nut/` mirrors `/etc/nut` plus the shutdown script. Two files carry passwords
and are stored with placeholders:

- `upsd.users` — two accounts upsd accepts:
  - `[admin]` (`CHANGEME`): `actions = SET`, `instcmds = ALL` (used by `upsmon`);
  - `[peanut]` (`PEANUT_PASSWORD`): safe instant commands only (battery tests
    and beeper control — no power-off or reboot commands);
- `upsmon.conf` — `MONITOR apc@localhost 1 admin CHANGEME master`.

The real passwords are `admin_password` and `peanut_password` in
`secrets/nut.yaml` (and `peanut_password` is mirrored in
`hosts/peanut/secrets.yaml` for CT 217), encrypted with sops.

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

`upssched.conf` turns raw UPS events into timers:

- **On battery (`ONBATT`)**: waits 30 s before notifying (ignores brief flickers).
  If power returns before 30 s, the timer is cancelled silently; if it returns
  afterward, `onbatt-resolved` confirms restoration.
- **Low battery (`LOWBATT`)**: checks `ups.status` and ignores spurious `LB`
  events while the UPS is online (`OL`); otherwise sends an immediate urgent
  notification while `upsmon` triggers `SHUTDOWNCMD` after `FINALDELAY` (5 s).
- **Communication loss (`COMMBAD` / `NOCOMM`)**: waits 60 s / 30 s before
  alerting, and cancels on `COMMOK`.
- **Replace battery (`REPLBATT`)** and **forced shutdown (`FSD`)**: notify
  immediately.

`upssched-cmd` sends notifications to `https://ntfy.puccia.org/ups` (with a 5 s
timeout so a down network never blocks shutdown) and logs to
`/var/log/nut-events.log`.

## The shutdown

On low battery or forced shutdown, `upsmon` runs `proxmox-ups-shutdown.sh`
(guarded by `flock`). The script sends an urgent ntfy notification (with a 5 s
timeout), calls `pvesh create /nodes/puccia/stopall --timeout 60 --force-stop 1`
so Proxmox stops every VM and container in reverse `startupOrder`, syncs disks,
and powers off the node. With `allow_killpower` enabled, NUT can cut UPS
output power via `/lib/systemd/system-shutdown/nutshutdown` once the host
powers off (`ups.delay.shutdown` is fixed at `20` s on the BX750MI firmware).
`POWEROFF_WAIT=60` in `nut.conf` avoids power-race limbo: if utility power
returns during shutdown and the UPS stays on, `nutshutdown` forces a reboot
after `60` s instead of leaving the node powered off.

## Scheduled battery test

`/etc/cron.d/ups-battery-test` runs `/usr/local/bin/ups-battery-test.sh` on the
1st of each month at `03:00`. It skips when the UPS is not online or below
`90%` charge, triggers `test.battery.start.quick`, logs the result to
`/var/log/nut-events.log`, and sends a high-priority ntfy alert if the test
does not report `Done and passed`.

## PeaNUT

CT 217 serves the dashboard at `nut.puccia.org` with built-in authentication
disabled (`AUTH_DISABLED=true`). `/run/peanut/settings.yml` is rendered from
`hosts/peanut/secrets.yaml` and mounted at `/config/settings.yml:ro` to read
`upsd` on `10.0.46.1:3493` using the scoped `[peanut]` account for safe
instant commands (battery tests and beeper control).
