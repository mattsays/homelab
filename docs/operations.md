# Operations

How a change reaches a container, and what to do when it does not.

## The two artifacts

| Artifact | Built | Used |
| --- | --- | --- |
| **Base image** (`nixosConfigurations.base`) | once, and again only when the base changes | `pct create` for every new container |
| **Service closure** (`nixosConfigurations.<svc>`) | on every deploy, on **`builder`** (`10.0.46.225`) | Colmena copies it to the container (with Harmonia cache on `:5000`) |

**`builder` (VMID 225, `10.0.46.225`) is the central deploy node.** It runs
Colmena, holds the shared `/nix/store` cache (served over the LAN by Harmonia),
and is required to deploy or rebuild the fleet. Running containers keep their
own local `/nix/store`, so if `builder` is down the homelab continues running;
only deployments wait until it is back.

The base image is NixOS + sshd + the key, nothing else. It exists so a container
is created in seconds; the service arrives with the first deploy.

## Commands

```bash
# On builder (10.0.46.225): /root/homelab
colmena apply --on @active       # deploy every active container in parallel
colmena apply --on immich        # deploy one host
colmena exec -- uptime           # run a command across the fleet

# Reconcile Proxmox + deploy via flake apps (requires sops age key):
nix run                          # reconcile Proxmox, then colmena apply --on @active
nix run .#deploy -- immich       # same, but only that host
nix run .#infra-apply            # only the containers
```

To bootstrap `builder` from scratch on a Proxmox node:

```bash
curl -fsSL https://raw.githubusercontent.com/mattsays/homelab/main/scripts/install.sh | bash
```

Every entry point reconciles first. `deploy -- <svc>` still reconciles the whole
fleet: containers and services are two layers.

A deploy with nothing to change prints *No changes* and never prompts — OpenTofu
asks only when the plan is non-empty, which is exactly when you want to look.
`HOMELAB_YES=1` skips the question for unattended runs.

## Startup order

Every container declares `startupOrder` in `topology.nix`. Proxmox starts lower
orders first, stops them last, and starts containers sharing an order by VMID.
The tiers encode the dependency chain:

| Order | What | Why |
| --- | --- | --- |
| 0 | `dns`, `tailscale`, `singbox`, `wireguard` | DNS and the network tunnels |
| 1 | `caddy` | every public name goes through the proxy |
| 2 | `ddns`, `exit` | public record and the tailnet exit node |
| 3 | `kanidm` | identity provider, before every OIDC client |
| 4–7 | `mediarr`, `downloadarr`, `controllarr`, `playarr` | the media chain in dependency order |
| 8 | the other services | independent of each other |
| 9 | `firefox` | `onboot=0`, started by hand |

## Updating the base image

The base LXC template (`nixos-base-x86_64-linux.tar.xz`) is built automatically
by `.github/workflows/build-base-image.yml` whenever `modules/base.nix` or
`secrets/beszel-token.yaml` changes, and published to the `base-latest` GitHub
Release.

To refresh the template cached on Proxmox for future containers:

```bash
curl -fL -o /var/lib/vz/template/cache/nixos-base-x86_64-linux.tar.xz \
  https://github.com/mattsays/homelab/releases/download/base-latest/nixos-base-x86_64-linux.tar.xz
```

Existing containers are unaffected: the template is ignored at plan time and
matters only at creation.

## When something breaks

| Symptom | Cause |
| --- | --- |
| Container unreachable, `pct exec` works | created with `ostype unmanaged`; it must be `nixos` so Proxmox writes the network config |
| Service healthy inside, unreachable outside | module default binds `127.0.0.1`; look for a `listen`/`host` option |
| `systemctl status sshd` says "not found" while SSH works | socket activation: the unit is `sshd.socket` |
| `No space left on device` during a deploy | the **container**, not the builder: `nix-collect-garbage -d` inside it, and 4 GB is too small for a release closure |
| Deploy fails right after creating a container | the container is still booting; the deploy app waits for a login, but a first boot can be slow |
| `Host key verification failed` | a rebuilt container has a new host key; the deploy uses `StrictHostKeyChecking=accept-new` |
| `dnsmasq: Address already in use` | since 26.11 `systemd-resolved` keeps TCP 53 on `127.0.0.53/.54`; bind dnsmasq to its external address |
| `rpc.idmapd` pinned at 100% of a core in an NFSv4 client container | it kept a **deleted** `clnt*/idmap` pipe: the `clnt` directory is gone, the fd is not. `systemctl restart nfs-idmapd` clears it. Check with `ls -l /proc/$(pgrep -x rpc.idmapd)/fd` and look for `(deleted)` |
| `/data` empty in every media host after a boot | the USB library volume did not mount on the node and `nofail` let the boot continue: `findmnt /srv/media`, and `journalctl -b -u srv-media.mount` on the node |

### The idmapd spin

An NFSv4 client creates one directory per server in `/run/rpc_pipefs/nfs`
(`clntac1`, `clnt325a0`, …) and removes it when the mount goes away. On
nfs-utils 2.6.2, if the directory is removed while `rpc.idmapd` is holding its
`idmap` pipe, the daemon keeps the deleted inode and the poll loop never blocks
again: 100% of one core, for as long as it runs, with no log line at all.

The tell is the file descriptor, not `journalctl`:

```bash
pid=$(pgrep -x rpc.idmapd)
ls -l /proc/$pid/fd | grep deleted     # clnt… and clnt…/idmap, both "(deleted)"
ps -o stat= -p $pid                    # R, and a huge nonvoluntary_ctxt_switches
```

Many mount attempts make it likelier, so a `mount` loop is a cause as well as a
symptom: `mount /mnt/x` on a directory that is already mounted **re-runs the
mount**, and each run creates and tears down a client in `rpc_pipefs`. Guard
such a retry with `mountpoint -q`.

```bash
systemctl restart nfs-idmapd           # the fix, ~0 impact with sec=sys
```

## Rolling back

Colmena switches to the new generation via `switch-to-configuration`. For
anything with state, prefer a Proxmox snapshot before the change:

```bash
pct snapshot <vmid> before-<what>
```

The base image and the flake both live in git, so the other rollback is
`git revert` and deploy again.

## The scrutiny collector

The hub is a container, the collector is not: SMART needs the disks, and an
unprivileged container cannot see them. The Proxmox node runs it daily from
`/etc/cron.d/scrutiny-collector` against `/opt/scrutiny/bin`:

```
0 0 * * * root PATH=/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
  /opt/scrutiny/bin/scrutiny-collector-metrics-linux-amd64 run \
  --config /opt/scrutiny/config/collector.yaml >/dev/null 2>&1
```

Install or update it with:

```bash
./scripts/setup-proxmox-node.sh scrutiny
```

The binary and the hub must be the same version (default `0.10.0`, override
with `SCRUTINY_VERSION`). A mismatch does not fail loudly: the collector
uploads devices and the hub answers "device has no scrutiny UUID; skipping
registration", leaving the UI empty.

## The UPS stack

NUT belongs to the Proxmox node — the USB device and the shutdown command live
there — so it is not part of the fleet. Install or update it with
`./scripts/setup-proxmox-node.sh nut` (or run the script without arguments for
all node-level tasks). Its files and event flow are in [ups.md](ups.md).

## Proxmox VE TLS (ACME)

The Proxmox web UI and API (`10.0.46.1:8006`) hold a Let's Encrypt certificate
for `pve.puccia.org` (proxied by Caddy) and `host.puccia.org` (used directly by
OpenTofu), issued via Cloudflare DNS-01 using the `cloudflare_acme` token from
`hosts/caddy/secrets.yaml`. Proxmox renews it automatically; reapply on a fresh
node with:

```bash
./scripts/setup-proxmox-node.sh acme
```
