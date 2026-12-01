# Container workflow

How a service becomes a container, and what is built once versus per service.

## The two artifacts

| Artifact | Built | Used |
| --- | --- | --- |
| **Base image** (`nixosConfigurations.base`) | once, and again only when the base changes | `pct create` for every new container |
| **Service closure** (`nixosConfigurations.<svc>`) | every deploy, on the workstation | `deploy-rs` copies it to the container |

The base image is NixOS + sshd + the deploy key and nothing else. It exists so a
container can be created in seconds; the service arrives with the first deploy.
Updates never rebuild the image.

## Adding a service

1. **`topology.nix`** — one entry: vmid, ip, cores, memory, diskSize, domain.
2. **`hosts/<svc>/default.nix`** — the service config, nothing else.
3. **`deploy .#<svc>`** — deploy-rs builds on the workstation and switches the
   container.

Adding a service therefore touches two files and never a container by hand.

## Creating a container

Everything is one flake now: `topology.nix` → terranix → `config.tf.json` →
OpenTofu, and `deploy-rs` for the software. Two entry points:

```bash
nix run                           # = deploy-all
nix run .#deploy-all              # reconcile Proxmox, then deploy everything
nix run .#deploy -- spoolman      # reconcile, then deploy one service
nix run .#infra-apply             # only the containers, no deploy
```

Every entry point reconciles first. With an empty plan OpenTofu prints
"No changes" and returns without asking anything — a deploy with nothing to
change never destroys and never prompts. It asks only when the plan is
non-empty, which is exactly when you want to look.

Note that `deploy -- <svc>` reconciles the **whole** fleet before deploying that
one service: the containers and the services are two different layers. The token comes from `TF_VAR_proxmox_token`, or from
`terraform/secrets.tfvars` when run on the workstation.

The base image is the only manual step, and only when it changes:

```bash
nix build --print-out-paths .#nixosConfigurations.base.config.system.build.tarball
scp -i ~/.ssh/puccia.key \
  "$(nix build --print-out-paths .#nixosConfigurations.base.config.system.build.tarball)"/tarball/*.tar.xz \
  root@10.0.46.1:/var/lib/vz/template/cache/
```

## Gotchas found the hard way

**`--ostype nixos`, never `unmanaged`.** Proxmox 9 ships
`/usr/share/perl5/PVE/LXC/Setup/NixOS.pm`: with `ostype nixos` it writes the
systemd-networkd configuration into the container. With `ostype unmanaged` it
writes nothing, `eth0` stays down with no address, and the container is
unreachable — while `pct exec` still works, which makes it look like an SSH
problem.

**Module defaults bind to localhost.** `services.spoolman` defaults to
`listen = "127.0.0.1"`. The service looks healthy from inside and is unreachable
from outside. Every service module has to be checked for a `listen`/`host`
option.

**Socket-activated sshd.** With `services.openssh.startWhenNeeded` at its
default, NixOS enables `sshd.socket` and no `sshd.service`. `systemctl status
sshd` therefore says "could not be found" while SSH works fine — do not read
that as a broken image.
