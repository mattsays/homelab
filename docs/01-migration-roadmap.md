# NixOS-in-LXC migration — roadmap

Working plan for moving the homelab from Debian containers managed by OpenTofu +
Ansible to NixOS containers declared in a flake.

- **Written:** 2026-11-29
- **Branch:** `nixos` (local only, not pushed)
- **Baseline:** commit `6008373`, tag `pre-nixos-2026-11`
- **State reference:** [`docs/00-current-state/`](00-current-state/README.md)
- **Status:** phase 0 (the Mac builder) **done**; phase 2 (first container) in progress. Nothing migrated yet.

## Starting point

| Fact | Value |
| --- | --- |
| Containers | 36 (35 running) |
| Disk free on `local-lvm` | 163 GB (55.4% used, after the 2026-11-29 cleanup) |
| Memory committed | ~86 GB on 15 GiB physical — no builds on this node |
| Builder for `x86_64-linux` | **none** — Apple Silicon Mac, no Linux builder yet |
| IaC coverage | 19 containers by OpenTofu, 20 by Ansible, 15 by neither |
| Critical data | immich and Nextcloud, both on the same USB SSD |

## Decisions that block the start

1. **Who applies the `nix-darwin` bump.** `~/Documents/nix-config` is the owner's
   working environment; breaking it stops the Mac, not the lab.
2. **PBS prune policy.** Currently `keep-all=1` at 87% — nothing is ever deleted.
   Proposed: `keep-daily=7, keep-weekly=4, keep-monthly=3`.
3. **Addressing for the new fleet.** Proposed: VMID 200-299, `10.0.46.2xx`,
   nothing reused, so no existing container is touched.

## Phase 0 — the Mac becomes the builder — DONE (2026-11-30)

Delivered without waiting for the 26.11 release, which had not happened yet:
`nix.linux-builder.package` points at `darwin.linux-builder-vz` from a **separate
nixpkgs input pinned to the `release-26.11` branch**, while the rest of the
system stays on 25.11. The nix-darwin 25.11 module drives it unchanged.

Verified, not assumed:

```
$ nix build --impure --expr '...x86_64-linux.hello.overrideAttrs...'
copying path '/nix/store/...-hello-2.12.3' from 'ssh-ng://builder@linux-builder'
```

- `/etc/nix/machines` carries `ssh-ng://builder@linux-builder aarch64-linux,x86_64-linux ...`
- the launchd service runs from `/var/lib/linux-builder` with
  `NIX_SSL_CERT_FILE` set; the guest boots on demand and stops after 10 idle
  minutes
- first build after a cold guest: ~4 min (mostly boot); warm builds are normal

Deviations recorded along the way:

| Change | Why |
| --- | --- |
| `flake.lock` now tracked in `~/Documents/nix-config` | it was gitignored, so the lock was stale relative to the 25.11 inputs |
| `docker` → `docker_29` | docker-28.5.2 is marked insecure and blocked evaluation |
| `telegram-desktop` temporarily disabled | not in cache.nixos.org for aarch64-darwin; the switch would compile it for 30-60 min |
| `homebrew.onActivation.cleanup = "none"` | brew 5.1.7 disabled `brew bundle --cleanup`, which aborted the activation |

Still open from this phase:

1. **Telegram**: re-enable as a nix package (one long build) or move to the
   `telegram` cask once nix-homebrew ships a brew newer than 5.1.7 — the cask
   crashes today in `process_depends_on`.

## Phase 1 — safety net (independent of Nix)

These can be done before the release and should be done before the first
container is created.

1. **PBS prune policy**, then verify free space and **run a restore** of one
   container to a scratch VMID.
2. **Back up `/etc/pve`** — it is the definition of all 36 containers and exists
   in no backup. A nightly `tar` to the PBS datastore is enough to start.
3. **Monthly `pct fstrim`** on all running containers. The pool reached 91% on
   blocks that no longer had data; nothing trims automatically.

**Exit criteria:** a restore has been demonstrated, not assumed, and `/etc/pve`
can be recovered.

## Phase 2 — the first NixOS container

The image is a **bootstrap artifact, not a per-service build**: one base image,
cloned for every container, with the service arriving through a deploy. The
per-service image was the original plan and was dropped on 2026-11-30 — the
tarball is ~1.5 GB of xz and every service shares 99% of it, so twenty services
would mean twenty compressions of the same bytes.

1. Build `nixosConfigurations.base` (`system.build.tarball`): NixOS 26.05, sshd,
   the deploy key, no service.
2. Upload it to `/var/lib/vz/template/cache/`.
3. `pct create 200` from that tarball: VMID 200 / `10.0.46.200`, 1 core,
   512 MiB, 4 GB rootfs, `features: nesting=1`, unprivileged.
4. Verify: boot, SSH with `puccia.key`, `10.0.46.200` on `eth0`, hostname taken
   from Proxmox.
5. **Drill the loop:** `pct snapshot` → deploy-rs applies `spoolman` → a second
   deploy reports "nothing to do" → a deliberately broken config is reverted.

**Exit criteria:** two consecutive no-op deploys and one induced failure that
recovers on its own. This — not "the service runs" — is the gate.

## Phase 3 — repository skeleton — mostly done (2026-11-30)

Already in the tree:

```
flake.nix                  # nixosConfigurations from topology + base image + deploy
flake.lock                 # committed
topology.nix               # vmid, ip, cores, memory, disk, domain per host
hosts/<svc>/default.nix    # thin service config (spoolman is the first)
modules/base.nix           # proxmoxLXC profile, ssh, firewall, nix settings
deploy.nix                 # deploy-rs nodes generated from topology
infra/default.nix          # Proxmox resources, generated from topology (terranix)
tofu/                      # OpenTofu workdir: state + the generated config.tf.json
```

Still missing: `scripts/deploy.sh` (snapshot + health check + rollback),
`checks/` (fmt, statix, deadnix, topology consistency) and
`modules/{secrets,logging}.nix`.

**Exit criteria:** `nix flake check` is green, `tofu plan` on the generated
tfvars has no diff, and one host is described entirely inside `topology.nix`.

## Phase 4 — canary, then the proxy

1. **`spoolman`** — the owner does not use it, so breaking it costs nothing, but
   it has the shape of a real service (web + SQLite + data).
2. **`ntfy`** — small, no database, but genuinely used.
3. **`caddy`** — 47 site blocks, 50 hostnames, wildcard certificate through ACME
   DNS-01 on Cloudflare. Keep the address `10.0.46.121` or update the single
   `net.puccia.org` A record; the names themselves never change.

## Phase 5 — the rest of the fleet

Suggested order, from lowest to highest risk:

| Group | Services | Why here |
| --- | --- | --- |
| A — stateless | `ddns`, `searxng`, `peanut`, `myspeed`, `scrutiny`, `alloy` | no state, rollback is trivial |
| B — small DB | `vaultwarden`, `homebox`, `romm`, `pocketid`, `lldap`, `couchdb`, `anki` | one SQLite/Postgres each, small datasets |
| C — critical data | `immich`, `nextcloud` | migrations are irreversible; snapshot + PBS + version pin |
| D — infrastructure | `pihole` | it is the DNS for everything, including this plan |

**Before any of this: decide the fate of the 12 containers the owner does not
use** (`plantit`, `grafana`, `influxdb`, `loki`, `rustdesk`, `music`, `grocy`,
`reactive-resume`, `spoolman`, `anki`, `openchamber`, `tev1`). Decommissioning
them is cheaper than migrating them and shrinks the fleet by a third. Two
exceptions need an explicit decision because they hold infrastructure roles
rather than user-facing ones: `reality` (public tcp/443) and `loki` (log
pipeline, currently unused).

## Definition of done

- `ansible/` deleted, `terraform/main.tf` empty of legacy modules.
- Every service described in `topology.nix`; Caddy routes and Pi-hole records
  generated from it.
- Two no-op deploys per host and one restore drill per stateful service.
- No container that no longer exists in the repository.

## Risks

| Risk | Mitigation |
| --- | --- |
| 26.11 is brand new | use it for stateless hosts first; immich/nextcloud wait |
| `deploy-rs` rolls back activation, not application health | `scripts/deploy.sh` gates on a health check |
| Caddy concentrates 50 hostnames | migrate it alone, with the old container stopped but intact |
| Photos and cloud data share one USB SSD | move to the DAS before migrating either |
| Secrets bootstrap in ephemeral containers | per-host key delivered at creation; v1 may use one shared key |
| The repository is **public** on GitHub | the baseline docs contain internal IPs and hostnames; do not push until that is decided |

## Open questions

1. Who applies the `nix-darwin` bump?
2. PBS retention policy?
3. VMID 200-299 / `10.0.46.2xx` confirmed?
4. Decommission list: which of the 12 unused containers are actually dead?
5. Are `reality` and `loki` dead or infrastructure?
