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

```bash
# 1. build the base image (uses the x86_64 builder on the Mac)
nix build --print-out-paths .#nixosConfigurations.base.config.system.build.tarball

# 2. copy it to the node
scp -i ~/.ssh/puccia.key \
  "$(nix build --print-out-paths .#nixosConfigurations.base.config.system.build.tarball)"/tarball/*.tar.xz \
  root@10.0.46.1:/var/lib/vz/template/cache/

# 3. create the container from it
ssh -i ~/.ssh/puccia.key root@10.0.46.1 '
  TAR=$(ls -t /var/lib/vz/template/cache/nixos-image-lxc-proxmox-*.tar.xz | head -1)
  pct create 200 "local:vztmpl/$(basename $TAR)" \
    --hostname spoolman --cores 1 --memory 512 --swap 512 \
    --rootfs local-lvm:4 \
    --net0 name=eth0,bridge=vmbr1,ip=10.0.46.200/24,gw=10.0.46.1 \
    --nameserver 10.0.46.101 --features nesting=1 --unprivileged 1 \
    --ostype nixos --onboot 1 --start 1
'

# 4. deploy the service
nix run github:serokell/deploy-rs -- .#spoolman
```

## Rules

- The base image contains **no secrets**: only the public key.
- A container is disposable: everything it needs is in `topology.nix` and
  `hosts/`. Rebuilding it means repeating the four steps above.
- Proxmox owns the address, the hostname and `/etc/resolv.conf`;
  `proxmoxLXC.manageNetwork = false` makes NixOS accept them instead of fighting.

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
