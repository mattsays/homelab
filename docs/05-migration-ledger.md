# Migration ledger

Which service runs where, and what it replaced. The baseline of everything is in
[`00-current-state/`](00-current-state/README.md); this file tracks the move.

| Service | New | Old | Status |
| --- | --- | --- | --- |
| spoolman | CT 200 / `10.0.46.200` | CT 134 `spoolman` | migrated, old still running |
| caddy | CT 201 / `10.0.46.201` | CT 121 `caddy` | deployed, **DNS not switched yet** |
| ddns | CT 202 / `10.0.46.202` | CT 112 `ddns` | **migrated**, old stopped |
| beszel | CT 203 / `10.0.46.203` | CT 107 `grafana` + CT 108 `influxdb` | hub deployed, agents waiting for the token |
| dns | CT 204 / `10.0.46.204` | CT 101 `pihole` | **migrated**, containers use it; LAN still on pihole |

## Notes per service

**caddy** — the new proxy has every route of the old Caddyfile (48 vhosts:
`hosts/caddy/routes.nix` for the ones not migrated yet, `hosts/spoolman/routes.nix`
for the migrated one) and a real Let's Encrypt wildcard certificate
(`/var/lib/acme/cloudflare.env` provisioned from the legacy certbot token).

`net.puccia.org` still points at `.121`, so production traffic does not use it.
Two routes are deliberately missing and would break at the switch:

- `pbs.puccia.org` / `pvebackups.puccia.org` — the upstream is reached through a
  WireGuard link that lives inside the old caddy container;
- `muos.puccia.org` — the upstream is a Tailscale address and the new proxy is
  not on the tailnet.

Either give the new caddy those two links, or keep a chain to `.121` for those
two names only.

**ddns** — `services.cloudflare-ddns`, same tool as the old Docker container.
Token in `/var/lib/secrets/cloudflare-ddns.env` (not in the store); record
`ddns.puccia.org` is DNS-only, IPv6 disabled because the uplink has none.
Verified: detected the public IPv4 and reported the record up to date.

## Incident, 2026-12-01

Adding `startupOrder` to caddy was written as `{ ... } // lib.optionalAttrs (host ? startupOrder) { startup; lifecycle; }`,
which silently moved `lifecycle` under that condition: only caddy kept
`prevent_destroy` and `ignore_changes`, and the two hosts without a startup
order lost both. The next plan saw `template_file_id` on spoolman, decided it
forced a replacement, and recreated CT 200. Spoolman's database was empty, so
nothing was lost, but the guard that existed precisely to prevent this was off.

Two lessons, both now in the code:

- `lifecycle` is merged unconditionally, after the optional attributes, so it
  cannot be lost by a condition.
- `deploy.nodes.*.sshOpts` uses `StrictHostKeyChecking=accept-new`: a recreated
  container has a new host key, and strict checking turned a legitimate deploy
  into a failure.

**beszel** — hub at `http://10.0.46.203:8090` (the name does not resolve yet: the
CNAME goes through `net.puccia.org`, which still points at the old caddy). Every
host runs the agent, configured to connect outbound with a universal token; the
unit is skipped by `ConditionPathExists` until
`/var/lib/secrets/beszel-agent.env` exists.

**dns** — dnsmasq with the records generated from `topology.nix` and from the
same `routes.nix` set that caddy uses: a name that is a route becomes a CNAME to
`net.puccia.org`, a host without a route gets an A, and six infrastructure names
are listed by hand. `ddns.puccia.org` is deliberately absent: it is the public
Cloudflare record, not an internal one.

The eight CNAMEs that had no route (boot, calibre, finance, git, latex, mealie,
netboot, parts) and the two the owner removed (loki, desk) are gone on purpose.
pbs, pvebackups and muos are chained through the old caddy, which owns the
WireGuard and Tailscale links the new proxy lacks.

## Secrets provisioned by hand

These files are intentionally not in the repository. Recreating a container
means recreating them:

| File | On | Content |
| --- | --- | --- |
| `/var/lib/secrets/cloudflare-ddns.env` | CT 202 | `CLOUDFLARE_API_TOKEN=...` |
| `/var/lib/acme/cloudflare.env` | CT 201 | `CLOUDFLARE_DNS_API_TOKEN=...` (still missing) |
| `/var/lib/secrets/beszel-agent.env` | CT 200-203 | `TOKEN=...` (universal token from the hub) |
