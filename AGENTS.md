# AGENTS.md

Conventions and operational rules for agents working in this repository. Human
documentation lives in `docs/`; this file records required behavior, even when
a request does not mention it explicitly.

## Source of truth

`topology.nix` is the single source of truth for the fleet. It drives:

- Proxmox LXC definitions (`infra/default.nix` via terranix → OpenTofu)
- Colmena deployment targets (`flake.nix`)
- Caddy reverse-proxy routes (`lib/routes.nix` → `hosts/*/routes.nix`)
- Internal DNS records (`hosts/dns/`)

Do not hardcode host IPs, VMIDs, or hostnames in multiple places when they can
be read from `topology.nix` or `hosts/<name>/routes.nix`.

## Builder is the build and deploy node

All Nix builds and fleet deployments run on **`builder` (VMID 225,
`10.0.46.225`)** using **Colmena**:

- Repository path on `builder`: `/root/homelab`
- Shared `/nix/store` cache: served over the LAN by Harmonia on `:5000`
- Standard deploy commands (run on `builder`):
  - `colmena apply --on @active` — deploy all active containers
  - `colmena apply --on <host>` — deploy one host
  - `colmena apply --flake path:. --on <host>` — required when untracked
    `secrets/keys.nix` must be included in evaluation (git flakes ignore
    untracked files)
- For Proxmox container creation or resource changes, use `nix run` /
  `nix run .#infra-apply` (requires the sops age key).

Treat `builder` as essential for deploying or rebuilding the lab. Existing
containers keep running if `builder` is down because each has its own local
`/nix/store`.

## Deploying `singbox`

`singbox` carries the tunnel remote sessions often depend on, so restarting it
cuts remote SSH connections. Deploy it from `builder` on the LAN (or run the
switch detached on the node, as described in `docs/network.md`).

## Adding a service

1. Add the host entry to `topology.nix` with `vmid`, `ip`, `cores`, `memory`,
   `diskSize`, `lifecycle` (`ephemeral` or `persistent`), and `startupOrder`.
2. Create `hosts/<name>/default.nix`.
3. Add `hosts/<name>/routes.nix` if exposed via Caddy / internal DNS.
4. Add `hosts/<name>/secrets.yaml` and a matching rule in `.sops.yaml` if the
   host decrypts secrets.
5. Add/update a doc under `docs/` when the service needs operational notes.

## Host keys follow the container's life

Every container has an age key bound to its VMID (`host_<vmid>`) in
`secrets/hostkeys.yaml`. When asked to **delete or recreate a container**,
update its key in the same change even if keys are not mentioned:

- **Delete**:
  - Remove `host_<vmid>` from `secrets/hostkeys.yaml` (decrypt, edit,
    re-encrypt).
  - In `.sops.yaml`, remove the `&host<vmid>` anchor, its entry in the
    `secrets/beszel-token.yaml` recipient group, and the
    `hosts/<name>/secrets.yaml` creation rule.
  - Run `sops updatekeys -y` on every encrypted file that referenced the old
    recipient (at minimum `secrets/beszel-token.yaml`).
- **Recreate**:
  - Generate a fresh age key, store it as `host_<vmid>` in
    `secrets/hostkeys.yaml`, add its public key to `.sops.yaml`, and run
    `sops updatekeys -y` on every file the host decrypts.

If `sops` is not in `PATH`, run it with:

```bash
SOPS_AGE_KEY_FILE="$HOME/.config/sops/age/keys.txt" \
  nix shell nixpkgs#sops -c sops …
```

## Secrets hygiene

- Never commit plaintext secrets, `secrets/keys.nix`, or private age keys.
- Per-host secrets belong in `hosts/<name>/secrets.yaml`, encrypted via sops.
- Never print decrypted secret values in responses, logs, or commit messages.

## Documentation style

- Documentation (`README.md`, `docs/`, `AGENTS.md`, and code comments) must
  describe the **current state** of the repository and configuration. Do not
  record past decisions, replaced tools, or migration history.
- The **GitHub Wiki** (synced automatically from `docs/` via
  `scripts/sync-wiki.sh` and `.github/workflows/sync-wiki.yml`) is written for
  **humans**, not agents: keep wiki pages and `docs/` prose concise, scannable,
  and approachable — avoid jumping straight into heavy technical details or
  long walls of text. Keep strict agent-only rules in `AGENTS.md`.

## Git workflow

- Run `git status` and `git pull --ff-only` before making changes, because the
  repository may be updated from multiple hosts (e.g. `builder` and `t3code`).
- Keep edits minimal and scoped to the request.
- As soon as a configuration or doc change reaches a stable, verified state,
  commit and push all changes to `origin/main` (and pull on `builder` when
  deploying). Do not leave changes staged or uncommitted.
