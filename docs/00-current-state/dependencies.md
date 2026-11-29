# Dependencies

What depends on what, measured on **2026-11-29**, plus the external services the
lab relies on. No secret values are recorded here — only where they live.

## Identity and access

| Component | Address | Role |
| --- | --- | --- |
| PocketID | `10.0.46.104:1411` (`pocketid.puccia.org`) | OIDC provider used by services for login |
| lldap | `10.0.46.100:17170` (`ldap.puccia.org`) | LDAP directory, works together with PocketID |
| Proxmox WebAuthn | `pve.puccia.org` | WebAuthn relying party configured in `datacenter.cfg` |

There is **no `forward_auth` in the Caddyfile**: authentication is not enforced
at the proxy. Every service does its own OIDC/LDAP integration, which means the
proxy is not the security boundary and each service's auth configuration is a
separate thing to migrate.

## TLS

- Wildcard certificate for `*.puccia.org` on CT 121, obtained by **certbot with
  the Cloudflare DNS-01 plugin**, stored in `/etc/letsencrypt/live/puccia.org/`
  and mounted into the Caddy container.
- Renewal is a cron job inside CT 121.
- DNS-01 is not a preference here: there is no public HTTP port, so the HTTP-01
  challenge is impossible. A NixOS Caddy must keep `security.acme` with the
  Cloudflare DNS provider.

## Internal dependency graph

| If this dies | What breaks |
| --- | --- |
| 101 pihole | All `*.puccia.org` names: 8 A records + 58 CNAMEs, most of which point at `net.puccia.org` (Caddy). Services stay reachable by IP. |
| 121 caddy | Every HTTPS hostname — and, through `net.puccia.org`, the *address* of about 60 of them. Upstreams stay reachable by `IP:port`. |
| 104 pocketid | Logins on every service that uses OIDC. SSH and the Proxmox UI (key/WebAuthn) are unaffected. |
| 100 lldap | Anything authenticating via LDAP; PocketID itself keeps working |
| 120 wireguard | Remote access to `10.0.46.0/24` via the main VPN |
| 110 exit | The Tailscale exit path |
| 123 tailscale | Fallback access, exit node, and the NFS library from the friend's server |
| 112 ddns | The Cloudflare A record stops following the dynamic public IP; remote access dies on the next IP change |
| `data_ssd` (USB SSD) | **Photos and cloud files at the same time** — the only two critical datasets |
| `data_1tb` (USB HDD) | Media library, ROMs (media is not backed up) |
| `sda` | Everything, including `/etc/pve` |

The tightest coupling in the lab is not a service: it is that the two critical
datasets share one external USB disk.

## Caddy route inventory

This is not a proxy configuration with a DNS zone next to it. It is **the**
service map: the deployed Caddyfile declares **60 hostnames**, while Pi-hole only
publishes 8 A records and 58 CNAMEs — most of them all pointing at
`net.puccia.org`, which is Caddy. DNS says "go to Caddy"; Caddy says where the
service actually is.

Two things matter for any migration:

1. **Upstreams are hardcoded IPs** (`10.0.46.119:2283`, …). Moving a service to a
   different address means editing the proxy, and nothing checks that the two
   agree. This is the drift already visible in the repository: `inventory.yaml`
   says `homepage` is `.102` (it is `plantit`) and `syncthing` is `.105` (it is
   `media`).
2. **Several routes point at nothing.** They will answer `502` forever and they
   make the route list look bigger than the real service inventory:

| Route | Upstream | Reality |
| --- | --- | --- |
| `firefox.puccia.org` | `.109:5800` | CT 109 is stopped |
| `boot.puccia.org`, `netboot.puccia.org` | `.137` | CT 137 is stopped and unbootable |
| `git.puccia.org` | `.136:3000` | CT 136 runs Xray on 443, nothing on 3000 |
| `latex.puccia.org` | `.133:80` | CT 133 is Homebox on 3100 |
| `todo.puccia.org` | `.117:3456` | nothing listening |
| `parts.puccia.org` | `.117:80` | nothing listening |
| `finance.puccia.org` | `.128:3000` | no container 128 |
| `calibre.puccia.org` | `.130:8080` | no container 130 |
| `mealie.puccia.org` | `.132:9925` | no container 132 |
| `muos.puccia.org` | `100.70.61.50:9090` | a Tailscale device, not a container |

The reverse mismatch used to exist too: nine names were published in Pi-hole with
no route at all — `beat`, `borg`, `chat`, `docs`, `drop`, `lidarr`, `llama`,
`musica`, `netflics`. They were removed from DNS on 2026-11-29 (backup on CT 101
at `/root/05-pihole-custom-cname.conf.bak-20261129`), so the CNAME layer and the
Caddyfile now differ by exactly one entry: `todo.puccia.org` has a route and no
name. That asymmetry is the reason `topology.nix` has to be the arbiter when the
route list is generated — neither file alone is complete.

## External services

| Service | Used for | Failure impact |
| --- | --- | --- |
| Cloudflare | public DNS, dynamic IP record, ACME DNS-01 | certificate renewal and remote access |
| Backblaze B2 | offsite copy of photos and Nextcloud files | offsite protection for the only critical data |
| Oracle VPS | PBS target (`pvebackups.puccia.org`) | all backups stop; the VPS is free tier, always on |
| Tailscale | fallback access, exit node, NFS to a friend's server | media library mount (hard NFS, so I/O blocks) |
| Friend's server `100.102.64.96` | read-only movies and TV mounts inside `media` | the media stack loses its library |
| FRITZ!Box | DHCP/DNS announcement, NAT forwarding | out of scope by owner decision |

## Where the secrets live

Paths only, no values:

| Secret | Location |
| --- | --- |
| Cloudflare API token (certbot) | `/opt/caddy/certbot/cloudflare.ini` on CT 121, and `ansible/caddy/cloudflare.ini` locally (gitignored) |
| Cloudflare token (DDNS) | inside CT 112 |
| TLS private keys | `/etc/letsencrypt/live/puccia.org/` on CT 121 |
| PBS encryption key | `encryption-key` in `/etc/pve/storage.cfg` |
| Proxmox API token | `terraform/secrets.tfvars` (gitignored) |
| Backblaze credentials | `backblaze_passwd` at the repository root (gitignored) |
| Per-service secrets | `ansible/*/secrets.env` (gitignored): `anki`, `openchamber`, `searxng` |
| SSH access to everything | `~/.ssh/puccia.key` on the workstation |
| PocketID / LDAP admin credentials | inside containers 104 and 100 |

## Implications for the NixOS migration

1. **IP addresses are part of the contract.** OIDC client registrations, the
   Caddyfile and the frontend URLs all point at `10.0.46.<vmid>`. Any migration
   that changes an address has to update three places that currently have no
   shared source.
2. **PocketID and lldap are prerequisites, not services.** If they move, every
   OIDC client breaks until it is re-pointed. Migrate them late, or keep their
   addresses identical.
3. **Caddy is the biggest single migration in the fleet** — not because Caddy is
   hard, but because it concentrates 60 upstreams, the TLS policy, the address
   layer (`net.puccia.org`) and the auth assumptions in one place. It is also the
   only place where the service map exists in a form a machine can read.
4. **The public ingress is owned by containers the owner does not use**
   (`reality` on tcp/443, `singbox` on udp/443). That has to be decided before
   anything is deleted, or remote access silently disappears.
5. **Two critical datasets on one USB disk** is a risk that survives any
   migration; moving them to the planned DAS should be scheduled independently.
