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
TEMPLATE_URL=<url-to-base-tarball> \
  curl -fsSL https://raw.githubusercontent.com/mattsays/homelab/main/scripts/install.sh | bash
```

Every entry point reconciles first. `deploy -- <svc>` still reconciles the whole
fleet: containers and services are two layers.

`secrets/keys.nix` is untracked, so a deployment evaluated through the git
flake does not see it: `keys.<name>` falls back to empty, and the services that
read those keys (Prowlarr discovery in qui, the *arr keys) fail at activation
while the rest deploys fine. Use a path flake (`colmena apply --flake path:. --on <host>`)
when those keys must be visible.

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

Only when `modules/base.nix` changes, and only for containers created later.

```bash
nix build --print-out-paths .#nixosConfigurations.base.config.system.build.tarball
scp -i ~/.ssh/puccia.key \
  "$(nix build --print-out-paths .#nixosConfigurations.base.config.system.build.tarball)"/tarball/*.tar.xz \
  root@10.0.46.1:/var/lib/vz/template/cache/
```

Then point `topology.template` at the new file. Existing containers are
unaffected: the template is ignored at plan time and matters only at creation.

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

Colmena switches to the new generation via `switch-to-configuration` (it does
not have deploy-rs magic rollback). For anything with state, prefer a Proxmox
snapshot before the change:

```bash
pct snapshot <vmid> before-<what>
```

The base image and the flake both live in git, so the other rollback is
`git revert` and deploy again.

## The scrutiny collector

The hub is a container, the collector is not: SMART needs the disks, and an
unprivileged container cannot see them. The Proxmox node runs it from cron,
against `/opt/scrutiny/bin`:

```
0 0 * * * /opt/scrutiny/bin/scrutiny-collector-metrics-linux-amd64 run \
  --api-endpoint "http://10.0.46.209:8080"
```

The binary and the hub must be the same version. A mismatch does not fail
loudly: the collector uploads devices and the hub answers "device has no
scrutiny UUID; skipping registration", leaving the UI empty. After upgrading
`services.scrutiny`, replace the binary on the node with the matching release.

This is the one piece of the fleet that is not in the repository.

## The UPS stack

NUT belongs to the Proxmox node — the USB device and the shutdown command live
there — so it is not part of the fleet. Its files, the update procedure and the
event flow are in [ups.md](ups.md).
