<div align="center">
  <img src="assets/puccia.png" alt="puccia" width="300">
  <h1>PucciaLabs</h1>
  <p>One Proxmox node, one Nix flake (NixOS 26.11).<br>
  The whole homelab in code.</p>
</div>

---

Every service is one directory under `hosts/` plus one entry in `topology.nix`. Containers are reconciled with OpenTofu, configured with NixOS, and deployed from `builder` with Colmena.

## Stack

| Layer | Tool | Lives in |
| --- | --- | --- |
| Containers | terranix → OpenTofu (`bpg/proxmox`) | `infra/default.nix` |
| Host config | NixOS 26.11, deployed by Colmena from `builder` | `hosts/<svc>/`, `modules/base.nix` |
| Secrets | sops + sops-nix, one age key per VMID | `secrets/`, `hosts/<svc>/secrets.yaml` |
| Reverse proxy | Caddy (ACME TLS) | `hosts/caddy/` |
| Internal DNS | dnsmasq (records generated) | `hosts/dns/` |

## Deploy

### Bootstrap `builder` (one-liner on the Proxmox node)

```bash
curl -fsSL https://raw.githubusercontent.com/mattsays/homelab/main/scripts/install.sh | bash
```

If the NixOS base tarball is not already cached in `/var/lib/vz/template/cache/`, the script downloads it automatically from the latest GitHub Release and prints the remaining manual steps for SSH keys and secrets.

### Day-to-day commands

```bash
# On builder (10.0.46.225), inside /root/homelab
colmena apply --on @active       # deploy all active containers in parallel
colmena apply --on immich        # deploy one host
colmena exec -- uptime           # run a command across the fleet

# Reconcile Proxmox + deploy (requires the sops age key)
nix run                          # tofu apply, then colmena apply --on @active
nix run .#deploy -- immich       # same, for one host
nix run .#infra-apply            # Proxmox containers only
```

## The fleet

| VMID | Host | Address | What |
| --- | --- | --- | --- |
| 201 | `caddy` | `10.0.46.201` | Reverse proxy (`net.puccia.org`) |
| 202 | `ddns` | `10.0.46.202` | Cloudflare DDNS updater |
| 203 | `beszel` | `10.0.46.203` | Monitoring hub |
| 204 | `dns` | `10.0.46.204` | Internal DNS |
| 205 | `vaultwarden` | `10.0.46.205` | Password manager |
| 206 | `ntfy` | `10.0.46.206` | Push notifications |
| 208 | `homebox` | `10.0.46.208` | Home inventory |
| 209 | `scrutiny` | `10.0.46.209` | Disk SMART history |
| 210 | `myspeed` | `10.0.46.210` | Speed test history |
| 212 | `kanidm` | `10.0.46.212` | Identity provider (OIDC, LDAP) |
| 213 | `couchdb` | `10.0.46.213` | Obsidian sync database |
| 214 | `tailscale` | `10.0.46.214` | Tailnet node |
| 215 | `exit` | `10.0.46.215` | Tailnet exit node |
| 216 | `anki` | `10.0.46.216` | Anki sync server |
| 217 | `peanut` | `10.0.46.217` | UPS dashboard (NUT) |
| 218 | `firefox` | `10.0.46.218` | Container browser (manual start) |
| 219 | `immich` | `10.0.46.219` | Photo library and database |
| 220 | `singbox` | `10.0.46.220` | Public 443: VLESS+REALITY (TCP), Hysteria 2 (UDP) |
| 221 | `wireguard` | `10.0.46.221` | WireGuard VPN hub |
| 222 | `nextcloud` | `10.0.46.222` | Cloud files, calendar, contacts, Deck, Notes |
| 223 | `t3code` | `10.0.46.223` | T3 Code server (50 GB volume) |
| 224 | `courses` | `10.0.46.224` | Static course hub (`courses.puccia.org`) |
| 225 | `builder` | `10.0.46.225` | Deploy node (Colmena, `git`) + Nix builder & Harmonia cache (`:5000`) |
| 226 | `chinese` | `10.0.46.226` | Pinyin Studio (`chinese.puccia.org`) |
| 230 | `mediarr` | `10.0.46.230` | Media gateway (read-only SMB share over tailnet) |
| 231 | `downloadarr` | `10.0.46.231` | Torrent client behind VPN, Prowlarr, qui |
| 232 | `controllarr` | `10.0.46.232` | Sonarr, Radarr, recyclarr |
| 233 | `playarr` | `10.0.46.233` | Silo player |
| 240 | `romm` | `10.0.46.240` | ROM library, metadata and saves |

## Adding a service

1. Add an entry in `topology.nix` (`vmid`, `ip`, resources, `lifecycle`, `startupOrder`).
2. Create `hosts/<name>/default.nix`.
3. Optionally add `hosts/<name>/routes.nix` (Caddy + DNS pick it up automatically).
4. Optionally add `hosts/<name>/secrets.yaml` and a creation rule in `.sops.yaml`.
5. Run `nix run .#deploy -- <name>` (or `colmena apply --on <name>` once created).

## Layout

```text
topology.nix          Single source of truth for the fleet
flake.nix             Hosts, Colmena hive, apps, devShell
infra/default.nix     terranix: Proxmox LXC definitions
modules/base.nix      Shared config: ssh, firewall, GC, DNS, cache, beszel agent
hosts/<name>/         default.nix, routes.nix, secrets.yaml
lib/routes.nix        Collects every routes.nix
scripts/install.sh    Bootstrap script for the builder LXC
secrets/              Encrypted store and per-VMID age keys
AGENTS.md             Conventions and workflows for AI agents
docs/                 Detailed guides
```

## Docs

| Guide | Topic |
| --- | --- |
| [operations.md](docs/operations.md) | Deployment, base image, rollback, troubleshooting |
| [caddy.md](docs/caddy.md) | Reverse proxy and route format |
| [network.md](docs/network.md) | Exposure, tunnels, DNAT rules |
| [secrets.md](docs/secrets.md) | Sops store, age keys, token rotation |
| [identity.md](docs/identity.md) | Kanidm accounts, groups, invitations |
| [ups.md](docs/ups.md) | NUT on Proxmox and PeaNUT |
| [immich.md](docs/immich.md) | Immich and its backup |
| [romm.md](docs/romm.md) | RomM and its backup |
| [nextcloud.md](docs/nextcloud.md) | Nextcloud, identity, backup |
| [media.md](docs/media.md) | Media stack, shared volume, VPN, Silo |
| [t3code.md](docs/t3code.md) | T3 Code server, volume, providers, access |
| [courses.md](docs/courses.md) | Static course hub and publishing |
| [backup.md](docs/backup.md) | Backup scope and restore procedure |
