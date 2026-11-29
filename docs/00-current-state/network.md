# Network

Measured from the node on **2026-11-29**. The physical network (ISP, FRITZ!Box,
switches, access points, VLANs) is **out of scope by owner decision**: it is not
documented here and nothing in this file depends on its details.

## Bridges on the node

| Bridge | Address | Physical ports | Purpose |
| --- | --- | --- | --- |
| `vmbr0` | `192.168.1.87/24`, gw `192.168.1.1` | `enp2s0` (Realtek RTL8111 GbE) | home LAN uplink, NAT egress |
| `vmbr1` | `10.0.46.1/24` | none | private service network, no DHCP |

`wlp1s0` (Realtek RTL8821CE) is down and unused. All containers sit on `vmbr1`
with static addresses; the node routes `.46.0/24` out through `vmbr0` with
`MASQUERADE`.

## Public ingress (the entire surface)

Three DNAT rules exist, all from `192.168.1.87` on `vmbr0`:

| Proto / port | Target | Purpose |
| --- | --- | --- |
| tcp 443 | `10.0.46.136` | Xray REALITY |
| udp 443 | `10.0.46.138` | sing-box / Hysteria2 |
| udp 51820 | `10.0.46.120` | WireGuard |

There is **no HTTP/HTTPS ingress to Caddy from the internet**, and the owner
confirms nothing else is published. Everything user-facing is reached over
WireGuard or Tailscale, or from the home LAN. Caddy terminates TLS with a
wildcard certificate obtained via DNS-01, which is consistent with having no
public HTTP endpoint.

## Addressing convention

`10.0.46.<vmid>` for every container, without exception: VMID 100 → `.100`,
VMID 142 → `.142`. Verified across all 36 containers. The convention is also
what makes the `<vmid>`-as-octet plan safe, and it is the single reason the
inventory must keep VMIDs stable.

One deviation: CT 111 (`myspeed`) is the only container whose `nameserver` is
`192.168.1.1`; everything else either has no explicit `nameserver` (inherits the
template's `resolv.conf` at creation) or points at the Pi-hole.

## DNS

Pi-hole (`10.0.46.101`, VMID 101) is the internal authoritative resolver for
`puccia.org`, and it works in **two layers**.

**1. Eight A records** (`/etc/pihole/custom.list`) — the names that do not go
through the proxy:

| Name | Address | Points at |
| --- | --- | --- |
| `net.puccia.org` | `10.0.46.121` | **Caddy — the ingress for everything else** |
| `dns.puccia.org` | `10.0.46.101` | Pi-hole itself |
| `host.puccia.org` | `10.0.46.1` | the Proxmox node |
| `media.puccia.org` | `10.0.46.105` | media host, reached directly |
| `loki.puccia.org` | `10.0.46.122` | Loki, reached directly |
| `desk.puccia.org` | `10.0.46.125` | RustDesk server |
| `oracle.puccia.org` | `10.0.0.8` | PBS VPS, over the WireGuard link inside Caddy |
| `rustico.puccia.org` | `10.0.0.5` | remote WireGuard peer |

**2. Fifty-eight CNAME records** (`/etc/dnsmasq.d/05-pihole-custom-cname.conf`),
almost all of them to `net.puccia.org`. Two are chained:
`navidrome → music → net` and `pvebackups → pbs → net`.

The resulting flow is:

```
browser → photos.puccia.org
        → CNAME net.puccia.org
        → A 10.0.46.121 (Caddy)
        → Caddy picks the upstream from the Host header
        → 10.0.46.119:2283
```

**DNS does not know where a service runs; Caddy does.** Three consequences:

- Adding a service means adding a CNAME *and* a Caddy route. Moving a service
  means editing only the Caddyfile — the name never changes. That is why the
  Caddyfile is the real service map of the lab, not the inventory.
- Names that bypass Caddy exist on purpose (`media`, `loki`, `host`, `dns`,
  `desk`) and behave differently in a migration: they point straight at an
  address.
- The certificate is a wildcard, so this scheme accepts any name without
  touching TLS.

Two cleanups on 2026-11-29 changed the shape of this layer:

- **Nine names were removed from Pi-hole** because they had no route at all:
  `beat`, `borg`, `chat`, `docs`, `drop`, `lidarr`, `llama`, `musica`,
  `netflics`. They now answer NXDOMAIN (previous file kept at
  `/root/05-pihole-custom-cname.conf.bak-20261129` inside CT 101). The CNAME
  layer went from 67 to 58 entries.
- **Nine dead routes were removed from Caddy** (`boot`, `netboot`, `git`,
  `latex`, `todo`, `parts`, `finance`, `calibre`, `mealie`), leaving 47 site
  blocks / 50 hostnames. `firefox` was kept on purpose.

The consequence is that **seven published names now reach Caddy and match
nothing**: `boot`, `git`, `latex`, `parts`, `finance`, `calibre`, `mealie`. Caddy
answers an empty `200`, which is less obvious than a 404 — their CNAMEs are still
in Pi-hole and can be removed or re-pointed whenever the service comes back.

Other DNS facts:

- Only three containers set Pi-hole explicitly as `nameserver`: 105 (`media`),
  118 (`scrutiny`), 121 (`caddy`). The others inherit whatever `resolv.conf`
  the template wrote at creation, so DNS configuration across the fleet is *not*
  uniform.
- Public DNS is Cloudflare. **The public IP is dynamic**; the only automation is
  the DDNS container (`10.0.46.112`) updating a Cloudflare record.
- No split-horizon or external DNS zone beyond that: `puccia.org` names for
  internal services resolve only through Pi-hole.

## VPNs

| Overlay | Container | Role |
| --- | --- | --- |
| WireGuard | `10.0.46.120`, `51820/udp` | main remote access, full route to `10.0.46.0/24` |
| WireGuard (second) | `wg0` inside CT 121, `10.0.0.7/32` | link to the PBS VPS (`10.0.0.8`) and the remote peer `10.0.0.5` |
| Tailscale | `10.0.46.123` | three separate jobs (below) |

`10.0.0.0/24` is a **second private range** that exists only through that
`wg0` tunnel inside Caddy: the node itself has no interface on it. This is what
makes `pbs.puccia.org` work — the name CNAMEs to `net.puccia.org` (Caddy), and
Caddy reaches `oracle.puccia.org` (`10.0.0.8`) over `wg0`. The PBS route
therefore depends on Pi-hole *and* on a WireGuard tunnel that lives inside the
proxy container.

Tailscale is used for three distinct things:

1. **Fallback access** to the private network if WireGuard is unavailable.
2. **Exit node**, provided by CT 110 (`exit`).
3. **NFS client for a friend's media library**: `media` mounts
   `100.102.64.96:/home/admin_0/media-stack/automatic-media/{movies,tv-shows}`
   read-only on `/mnt/pippo/*` over Tailscale.

The NFS mounts are an **external dependency outside the owner's control**: if the
friend's server or the Tailscale link is down, the media stack loses its library
(and the mounts are `hard`, so I/O blocks rather than failing).

## Risks

- Pi-hole is a single point of failure for *names*, not for connectivity: if it
  dies, services stay reachable by IP but every `*.puccia.org` breaks, including
  the Caddy admin route.
- Half the fleet has no explicit DNS configuration, so changing the resolver
  means touching containers, not one place.
- The three public ports are all proxy/VPN daemons on containers that the owner
  currently describes as candidates for decommissioning (`reality`, `singbox`).
  Removing them silently would close the only ingress paths.
- `vmbr1` has no DHCP: every new container needs a static address allocated by
  hand or by the topology definition.
