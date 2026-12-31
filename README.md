<div align="center">
  <img src="assets/puccia.png" alt="puccia" width="240">
  <h1>PucciaLabs</h1>
  <p>One Proxmox node, one Nix flake (NixOS 26.11).</p>
</div>

---

Every service lives in `hosts/<name>/` and is declared in `topology.nix`. Containers are managed with OpenTofu and deployed from `builder` with Colmena.

## Bootstrap

Run on the Proxmox node to create `builder` and clone the repo (downloads the latest NixOS base tarball automatically from GitHub Releases):

```bash
curl -fsSL https://raw.githubusercontent.com/mattsays/homelab/main/scripts/install.sh | bash
```

## Deploy

```bash
# On builder (10.0.46.225), inside /root/homelab
colmena apply --on @active       # deploy all active containers
colmena apply --on <host>        # deploy one host
nix run .#infra-apply            # reconcile Proxmox containers only
```

## Docs

- [AGENTS.md](AGENTS.md) — conventions and workflows for AI agents
- [operations.md](docs/operations.md) — deployments, base image, rollback, troubleshooting
- [secrets.md](docs/secrets.md) — sops store and per-VMID keys
- [network.md](docs/network.md) · [caddy.md](docs/caddy.md) · [identity.md](docs/identity.md) · [backup.md](docs/backup.md) · [ups.md](docs/ups.md)
- Services: [media.md](docs/media.md) · [immich.md](docs/immich.md) · [romm.md](docs/romm.md) · [nextcloud.md](docs/nextcloud.md) · [t3code.md](docs/t3code.md) · [courses.md](docs/courses.md)
