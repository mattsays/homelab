# NixOS-in-LXC migration — roadmap

Working plan for moving the homelab from Debian containers managed by OpenTofu +
Ansible to NixOS containers declared in a flake.

- **Written:** 2026-11-29
- **Branch:** `nixos` (local only, not pushed)
- **Baseline:** commit `6008373`, tag `pre-nixos-2026-11`
- **State reference:** [`docs/00-current-state/`](00-current-state/README.md)
- **Status:** nothing has been migrated. Phase 0 has not started.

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

## Phase 0 — the Mac becomes the builder

**Objective:** build `x86_64-linux` closures from the Mac, so deploys do not
depend on a Linux host.

1. **Commit and tag `~/Documents/nix-config`.** It has 5 dirty files including
   `flake.nix` and `modules/darwin/default.nix`. Without a clean commit there is
   no exact point to roll back to.
2. **Bump the three inputs together:** `nixpkgs-26.11-darwin`,
   `nix-darwin-26.11`, home-manager `release-26.11`. Verify the branch names at
   the time of the bump.
3. **Add the builder** in `modules/darwin/`:

   ```nix
   nix.linux-builder = {
     enable = true;
     package = pkgs.darwin.linux-builder-vz;
     systems = [ "aarch64-linux" "x86_64-linux" ];
     maxJobs = 4;
     supportedFeatures = [ "uid-range" "devnet" ];
   };
   ```

   `linux-builder-vz` lives in nixpkgs (`pkgs/top-level/darwin-packages.nix`):
   an aarch64-linux guest that translates `x86_64-linux` builds with Rosetta
   through Virtualization.framework. It does not exist before 26.11.
4. **Smoke test in increasing order:** a small `x86_64-linux` derivation, then a
   NixOS `toplevel`, then `nix copy` to a target.

**Exit criteria:** the third test passes. Compiling is worthless if the closure
cannot be transferred.

**Known traps:** `/nix` is case-insensitive on this Mac (silent hash mismatches
on the few derivations that write case-only-different files); the builder VM gets
8 GiB by default (`builder.memoryBytes` to raise it); it authenticates against
FlakeHub only for Determinate Nix, which is *not* used here.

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

1. Build the `proxmoxLXC` image with 26.11 (`nixos-rebuild build-image`), upload
   it to `/var/lib/vz/template/cache/`, mark it as a template.
2. Clone **VMID 200 / `10.0.46.200`** — no service inside, just the system.
3. Verify: boot, SSH with `puccia.key`, systemd health, `features: nesting=1`,
   and that Proxmox does not overwrite `/etc/resolv.conf` in a way that breaks
   the system.
4. **Drill the whole loop:** `pct snapshot` → `deploy-rs` applies a config → a
   second deploy reports "nothing to do" → a deliberately broken config must be
   reverted automatically.

**Exit criteria:** two consecutive no-op deploys and one induced failure that
recovers on its own. This — not "the service runs" — is the gate.

## Phase 3 — repository skeleton

```
flake.nix                  # devShells + nixosConfigurations + deploy
flake.lock                 # committed (it was gitignored until 2026-11-29)
topology.nix               # single source: vmid, ip, cores, ram, disks, domain
hosts/<svc>/default.nix    # thin service config
modules/{base,container,secrets,logging}.nix
deploy.nix                 # generated from topology
scripts/deploy.sh          # snapshot -> deploy -> health check -> rollback
checks/                    # fmt, statix, deadnix, topology consistency
```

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
