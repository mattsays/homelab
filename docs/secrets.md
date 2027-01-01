# Secrets

Every secret lives encrypted in this repository, and each container decrypts
**its own** at activation with a key that is stable per VMID: recreating a
container does not change its identity.

The deploy writes one thing only — the host's age key — then hands over to
sops-nix.

## The store

```bash
sops -d secrets/homelab.yaml       # look inside
sops hosts/caddy/secrets.yaml      # edit in place, re-encrypted on save
```

If `sops` is not in `PATH`, run it with:

```bash
SOPS_AGE_KEY_FILE="$HOME/.config/sops/age/keys.txt" \
  nix shell nixpkgs#sops -c sops …
```

| File | Encrypted for | Contains |
| --- | --- | --- |
| `secrets/homelab.yaml` | admin + recovery | the Proxmox `root@pam` password, used by `infra-apply` |
| `secrets/hostkeys.yaml` | admin + recovery | one age key per VMID |
| `hosts/<svc>/secrets.yaml` | that VMID + admin + recovery | the service's own values |
| `secrets/beszel-token.yaml` | every VMID + admin + recovery | agent token and the hub's public key |

## In the module

A service takes the path to its file:

```nix
sops.secrets."cloudflare_acme".sopsFile = ./secrets.yaml;

sops.templates."acme.env" = {
  content = "CLOUDFLARE_DNS_API_TOKEN=${config.sops.placeholder."cloudflare_acme"}\n";
  path = "/var/lib/acme/cloudflare.env";
  owner = "root"; group = "acme"; mode = "0440";
  restartUnits = [ "caddy.service" ];
};
```

`sops.secrets` writes the bare value; `sops.templates` is for consumers that
want `VAR=value`. A service that takes a path to a value only needs the first.

## The two keys a human must keep

| Key | Where |
| --- | --- |
| daily | `~/.config/sops/age/keys.txt` on the admin machine (e.g. `builder`, `10.0.46.225`) |
| recovery | **outside that machine** |

`.sops.yaml` encrypts every file to both. The per-VMID keys are themselves
encrypted in `secrets/hostkeys.yaml`, so they are not a third thing to keep.

If the admin machine is lost: put the recovery key in place, add the new
machine's public key with `age-keygen -y`, run `sops updatekeys -y` on every
file, and drop the old recipient.

## Adding a host or a secret

To add a host: generate an age key, store it in `secrets/hostkeys.yaml`, add its
public half to `.sops.yaml` and a `creation_rule` for its file.

To add a secret: `sops hosts/<svc>/secrets.yaml`, declare it in that host's
`default.nix`, and run `colmena apply --on <svc>` on `builder`. The container
decrypts it itself at activation.

To remove or recreate a host, its age key goes with it: the key is bound to the
VMID. On removal, delete `host_<vmid>` from `secrets/hostkeys.yaml`, the anchor
and creation rule from `.sops.yaml`, then `sops updatekeys -y` on every file
that names the old recipient (at least `secrets/beszel-token.yaml`). On a
recreation, generate a fresh key instead of reusing the old one.

## If a token is gone

None of these can be read again — the provider shows the value once. What
matters is the **scope**, because a token with the wrong permission fails as an
opaque error.

| Credential | Scope | To reissue |
| --- | --- | --- |
| Cloudflare (ACME) | Zone → DNS → Edit on `puccia.org`, Zone → Read | Cloudflare → API Tokens → Roll |
| Cloudflare (ddns) | Zone → DNS → Edit on `puccia.org` | same, a separate token |
| Proxmox `root@pam` password | full host access (required for LXC device passthrough) | `passwd root` on the Proxmox node, then update `secrets/homelab.yaml` |
| Beszel agent | — | hub → Settings → Tokens |
| SSH private key | — | `pct enter <vmid>`, or change the public half in `modules/base.nix` |

Losing one is not an outage: the certificate stays valid until renewal, and ddns
only needs its token when the public address changes.
