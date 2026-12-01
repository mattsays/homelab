# Migration ledger

Which service runs where, and what it replaced. The baseline of everything is in
[`00-current-state/`](00-current-state/README.md); this file tracks the move.

| Service | New | Old | Status |
| --- | --- | --- | --- |
| spoolman | CT 200 / `10.0.46.200` | CT 134 `spoolman` | migrated, old still running |
| caddy | CT 201 / `10.0.46.201` | CT 121 `caddy` | deployed, **DNS not switched yet** |
| ddns | CT 202 / `10.0.46.202` | CT 112 `ddns` | **migrated**, old stopped |

## Notes per service

**caddy** — serves spoolman, pve and pihole through the new proxy on `.201`, but
`net.puccia.org` still points at `.121`, so production traffic does not use it
yet. Two things block the switch: the Cloudflare token has to exist on the
container (`/var/lib/acme/cloudflare.env`, currently a self-signed placeholder),
and `pbs.puccia.org` needs the WireGuard link that only the old caddy has.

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

## Secrets provisioned by hand

These files are intentionally not in the repository. Recreating a container
means recreating them:

| File | On | Content |
| --- | --- | --- |
| `/var/lib/secrets/cloudflare-ddns.env` | CT 202 | `CLOUDFLARE_API_TOKEN=...` |
| `/var/lib/acme/cloudflare.env` | CT 201 | `CLOUDFLARE_DNS_API_TOKEN=...` (still missing) |
