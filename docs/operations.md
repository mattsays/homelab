# Operations

How a change reaches a container, and what to do when it does not.

## The two artifacts

| Artifact | Built | Used |
| --- | --- | --- |
| **Base image** (`nixosConfigurations.base`) | once, and again only when the base changes | `pct create` for every new container |
| **Service closure** (`nixosConfigurations.<svc>`) | on every deploy, on the workstation | deploy-rs copies it to the container |

The base image is NixOS + sshd + the key, nothing else. It exists so a container
is created in seconds; the service arrives with the first deploy.

## Commands

```bash
nix run                          # reconcile Proxmox, then deploy everything
nix run .#deploy -- spoolman     # same, but only that host
nix run .#infra-apply            # only the containers
```

Every entry point reconciles first. `deploy -- <svc>` still reconciles the whole
fleet: containers and services are two layers.

A deploy with nothing to change prints *No changes* and never prompts — OpenTofu
asks only when the plan is non-empty, which is exactly when you want to look.
`HOMELAB_YES=1` skips the question for unattended runs.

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

## Rolling back

deploy-rs has magic rollback: if activation fails, or the confirmation never
arrives, the previous generation is restored and the deploy exits non-zero.

For anything with state, prefer a Proxmox snapshot before the change:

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

NUT runs on the Proxmox node, not in a container: the driver owns the USB
device and `SHUTDOWNCMD` is what powers the node off when the battery is low.
A container failure there would mean a node that does not shut down, so this is
the one service that stays outside the fleet.

`nut/` is its source of truth. To change it:

```bash
nix run .#nut-apply
```

The app renders `upsmon.conf` and `upsd.users` with the admin password from
`secrets/nut.yaml`, installs the files on the node, restarts the driver, the
server and the monitor, and puts the previous `/etc/nut` back if one of them
does not come back. The password is never in the repository, in the store, nor
on a command line.
