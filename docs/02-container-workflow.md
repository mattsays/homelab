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

The resource is generated: `infra/default.nix` imports `topology.nix` and
terranix turns it into `config.tf.json`. There is no HCL to edit.

```bash
# 1. add the host to topology.nix, then regenerate the JSON
ln -sfn "$(nix build --print-out-paths .#infra)" tofu/config.tf.json

# 2. the API token, composed from the legacy secrets file
eval "$(grep -E '^token_(id|secret)' terraform/secrets.tfvars \
  | sed -E 's/^token_id *= *"?([^"]*)"?/TID=\1/; s/^token_secret *= *"?([^"]*)"?/TSEC=\1/')"
export TF_VAR_proxmox_token="$TID=$TSEC"

# 3. look, then apply
tofu -chdir=tofu plan
tofu -chdir=tofu apply

# 4. deploy the service
nix run github:serokell/deploy-rs -- .#<svc>
```

The base image still has to be built and uploaded when it changes:

```bash
nix build --print-out-paths .#nixosConfigurations.base.config.system.build.tarball
scp -i ~/.ssh/puccia.key \
  "$(nix build --print-out-paths .#nixosConfigurations.base.config.system.build.tarball)"/tarball/*.tar.xz \
  root@10.0.46.1:/var/lib/vz/template/cache/
```

## Safety model

- **`lifecycle = "ephemeral"`** (the default for new services): may be
  recreated. `"persistent"` sets `prevent_destroy` in the generated resource, so
  a plan that would destroy or replace it fails before touching anything.
- **The template is ignored after creation** (`ignore_changes`), because Proxmox
  does not record which image a container came from; moving the base image
  forward must not recreate containers.
- **In-place changes** (`cores`, `memory`) are applied by the provider; the
  container is restarted, the data is untouched.
- **Drift is whatever `plan` says it is.** Editing a container by hand shows up
  on the next plan; the fix is to change `topology.nix`.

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
