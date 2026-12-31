# AGENTS.md

Conventions for agents working in this repository. The human docs live in
`docs/`; this file records behaviour that must happen even when it is not
spelled out in the request.

## Host keys follow the container's life

Every container has an age key bound to its VMID (`host_<vmid>`), stored in
`secrets/hostkeys.yaml`. When the user asks to **delete a container or recreate
one**, delete that host's key as part of the same change, even if the request
does not mention keys:

- `secrets/hostkeys.yaml`: remove `host_<vmid>` (decrypt, edit, re-encrypt).
- `.sops.yaml`: on deletion, remove the `&host<vmid>` anchor, its entry in the
  `secrets/beszel-token.yaml` recipient group, and the
  `hosts/<name>/secrets.yaml` creation rule.
- Run `sops updatekeys -y` on every encrypted file that lists the old recipient
  (at minimum `secrets/beszel-token.yaml`).
- On recreation, generate a fresh age key, store it as `host_<vmid>`, add its
  public half to `.sops.yaml`, and run `sops updatekeys -y` on each file the
  host decrypts.

On this workstation sops is not in `PATH`; run it with
`SOPS_AGE_KEY_FILE="$HOME/.config/sops/age/keys.txt" nix shell nixpkgs#sops -c sops …`.

## Builder is the deploy node

All fleet deployments run from **`builder` (VMID 225, `10.0.46.225`)** using
**Colmena**. `builder` holds the cloned repository (`/root/homelab`), the
shared `/nix/store` build cache (served over the LAN by Harmonia on `:5000`),
and `colmena` + `git`. Treat `builder` as essential for deploying or
rebuilding the lab (existing containers keep running if it is stopped, since
each keeps its own local `/nix/store`).

## Deploying singbox

`singbox` carries the tunnel a remote workstation often uses, so restarting it
cuts remote SSH sessions. Deploy from `builder` in the LAN (or run the switch
detached on the node, as described in `docs/network.md`).

## Docs describe the current state

Documentation (`README.md`, `docs/`, `AGENTS.md`, and code comments) must
describe the **current state** of the repository and configuration. Do not
record past decisions, replaced tools, or migration history.

## Commit and push stable configurations

As soon as a configuration reaches a stable, verified state, commit and push
all changes to `origin/main` (and pull on `builder`). Do not leave changes
staged or uncommitted.
