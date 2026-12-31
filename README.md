<div align="center">
  <img src="assets/puccia.png" alt="puccia" width="300">
  <h1>PucciaLabs</h1>
  <p>One Proxmox node, one Nix flake.<br>
  The whole homelab in code.</p>
</div>

---

## What this is

One Proxmox node (`puccia`) runs a fleet of NixOS containers: the reverse
proxy, DNS, identity, media, backups and the rest. Every service is one
directory under `hosts/` plus one entry in `topology.nix`, and this repository
is the only place where the lab is described.

Nothing is clicked in a web UI and nothing is configured by hand: the fleet is
generated from `topology.nix`, deployed atomically with automatic rollback,
and a lost container is rebuilt from the repository.

## How it fits together

| Layer | Tool | Lives in |
| --- | --- | --- |
| Containers | terranix → OpenTofu (bpg/proxmox) | `infra/default.nix` |
| Host configuration | NixOS, pushed by Colmena from `builder` | `hosts/<svc>/`, `modules/base.nix` |
| Secrets | sops + sops-nix, one key per VMID | `secrets/`, `hosts/<svc>/secrets.yaml` |
| Reverse proxy | Caddy, TLS from ACME | `hosts/caddy/` |
| Internal DNS | dnsmasq, records generated | `hosts/dns/` |

## One command

```bash
nix run                      # reconcile Proxmox, then deploy every host
nix run .#deploy -- immich    # same, but only that host
nix run .#infra-apply         # only the containers
```

The first half generates `config.tf.json` from `topology.nix`, runs
`tofu apply`, and waits until the containers answer on SSH. The second half
runs **Colmena** from `builder` (`10.0.46.225`) to build each system into its
shared `/nix/store` (served over the LAN by Harmonia on `:5000`), copy the
closure, and activate it in parallel.

If nothing changed, nothing happens: a no-op plan prints *No changes* and
Colmena activates the same closure, which is a no-op too.

It needs a Nix installation with flakes, the sops age key of this machine (see
[secrets.md](docs/secrets.md)), and network access to the Proxmox node and to
the containers.

## The fleet

| VMID | Host | Address | What |
| --- | --- | --- | --- |
| 201 | `caddy` | `10.0.46.201` | the proxy, `net.puccia.org` |
| 202 | `ddns` | `10.0.46.202` | keeps the public Cloudflare record current |
| 203 | `beszel` | `10.0.46.203` | monitoring hub |
| 204 | `dns` | `10.0.46.204` | internal DNS for the lab |
| 205 | `vaultwarden` | `10.0.46.205` | password manager |
| 206 | `ntfy` | `10.0.46.206` | push notifications |
| 208 | `homebox` | `10.0.46.208` | home inventory |
| 209 | `scrutiny` | `10.0.46.209` | disk SMART history |
| 210 | `myspeed` | `10.0.46.210` | speed test history |
| 212 | `kanidm` | `10.0.46.212` | identity provider (OIDC, LDAP) |
| 213 | `couchdb` | `10.0.46.213` | Obsidian sync database |
| 214 | `tailscale` | `10.0.46.214` | tailnet node |
| 215 | `exit` | `10.0.46.215` | tailnet exit node |
| 216 | `anki` | `10.0.46.216` | Anki sync server |
| 217 | `peanut` | `10.0.46.217` | UPS dashboard (NUT) |
| 218 | `firefox` | `10.0.46.218` | browser in a container, started by hand |
| 219 | `immich` | `10.0.46.219` | photo library and database |
| 220 | `singbox` | `10.0.46.220` | both halves of the public 443: VLESS+REALITY (TCP), Hysteria 2 (UDP) |
| 221 | `wireguard` | `10.0.46.221` | WireGuard hub, the lab's own VPN |
| 222 | `nextcloud` | `10.0.46.222` | file cloud, calendar, contacts, Deck, Notes |
| 230 | `mediarr` | `10.0.46.230` | media gateway: SMB share (guest, read-only) over the tailnet |
| 231 | `downloadarr` | `10.0.46.231` | torrent client behind the VPN, Prowlarr, qui |
| 232 | `controllarr` | `10.0.46.232` | Sonarr, Radarr, recyclarr |
| 233 | `playarr` | `10.0.46.233` | Silo player |
| 240 | `romm` | `10.0.46.240` | ROM library, metadata and saves |
| 223 | `t3code` | `10.0.46.223` | T3 Code server on its own 50 GB volume |
| 224 | `courses` | `10.0.46.224` | static course hub (`courses.puccia.org`), published from `~/Documents/Courses` |
| 225 | `builder` | `10.0.46.225` | central deploy node (Colmena, `git`) + `x86_64-linux` Nix builder & Harmonia cache |
| 226 | `chinese` | `10.0.46.226` | Pinyin Studio (`chinese.puccia.org`), progress persisted in `progressi.json` |

## Adding a service

1. An entry in `topology.nix` — VMID, address, resources, public name, and
   whether the container may be rebuilt from scratch (`ephemeral`) or must never
   be destroyed (`persistent`).
2. A directory `hosts/<name>/default.nix` with the NixOS configuration.
3. Optionally `hosts/<name>/routes.nix` — the hostnames Caddy should serve.
4. Optionally `hosts/<name>/secrets.yaml` — encrypted values the container
   decrypts itself at activation.

Then `nix run`. Nothing else references the service by hand: the proxy collects
the routes, the DNS server derives the CNAMEs from the same list, and the
deploy app writes the host's key.

## Repository layout

```
topology.nix          the single source of truth for the fleet
flake.nix             hosts, Colmena hive, apps (deploy, infra-apply), devShell
infra/default.nix     terranix: one container per host
modules/base.nix      what every host shares: ssh, firewall, GC, DNS, agent
hosts/<name>/         default.nix, routes.nix, secrets.yaml
lib/routes.nix        collects every routes.nix
secrets/              encrypted store and per-VMID keys
tofu/                 OpenTofu working directory (state, not committed)
docs/                 the long form
```

## Secrets

Values live encrypted in git, and each container decrypts its own with a key
that is stable per VMID: rebuilding a container does not change its identity.
The deploy writes only that key; sops-nix does the rest.

The two keys a human must keep are the Mac's age key and an offline recovery
key. If both are lost, the encrypted files stay encrypted.

See [secrets.md](docs/secrets.md).

## Versions

The fleet runs a released NixOS branch, currently **26.11**. `flake.lock` pins
the exact revision, so `nix run` is reproducible: nothing moves until
`nix flake update`. A release jump is a deliberate operation, one host at a
time, with a snapshot of the containers that hold state.

## Docs

The README is the map; these are the details.

| | |
| --- | --- |
| [operations.md](docs/operations.md) | the commands, the two artifacts, and what breaks |
| [caddy.md](docs/caddy.md) | the proxy and the route format |
| [network.md](docs/network.md) | what is reachable from outside and the DNAT rules |
| [secrets.md](docs/secrets.md) | the store, the keys, how to reissue a token |
| [identity.md](docs/identity.md) | Kanidm: accounts, invitations, groups |
| [ups.md](docs/ups.md) | the UPS stack on the node, and PeaNUT |
| [immich.md](docs/immich.md) | the photo library and its backup |
| [romm.md](docs/romm.md) | the game library and its backup |
| [nextcloud.md](docs/nextcloud.md) | the file cloud, its identity and backup |
| [media.md](docs/media.md) | the four media hosts, the shared volume, the VPN, the player |
| [t3code.md](docs/t3code.md) | T3 Code on the lab, its 50 GB volume, providers and access |
| [courses.md](docs/courses.md) | the static course hub and its atomic publishing flow |
| [backup.md](docs/backup.md) | what is saved and how to restore it |
