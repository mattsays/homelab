# Credentials

Every secret lives encrypted in `secrets/homelab.yaml`, in this repository. The
hosts hold no key and no copy that survives a rebuild: the machine that deploys
decrypts, writes the files, and restarts what needs restarting.

## The store

```bash
sops -d secrets/homelab.yaml          # what is inside
sops secrets/homelab.yaml             # edit in place, re-encrypted on save
```

| Key | Consumer | Written to |
| --- | --- | --- |
| `proxmox_token` | the deploy app (OpenTofu) | never written to a host |
| `cloudflare_acme` | caddy, ACME DNS-01 | CT 201 `/var/lib/acme/cloudflare.env` |
| `cloudflare_ddns` | ddns | CT 202 `/var/lib/secrets/cloudflare-ddns.env` |

`hosts/<name>/secrets.nix` is the table of targets for that host: which key,
into which file, with which owner and mode, and which units to restart. It is read by the deploy app, which
writes a file **only when its content changes** — a deploy must not bounce a
service for a token that did not move.

## Two keys, two jobs

| Key | Where | Why |
| --- | --- | --- |
| daily | `~/.config/sops/age/keys.txt` on the Mac | what actually decrypts |
| recovery | **outside this machine**, e.g. a password manager | what reconstructs the store when the Mac is lost |

`.sops.yaml` encrypts each file to both. The recovery key never touches the
hosts and is not needed on a normal day.

If the Mac is lost: on the new machine, write the recovery key to
`~/.config/sops/age/keys.txt`, run `age-keygen -y` to get its public key, add it
to `.sops.yaml`, `sops updatekeys secrets/homelab.yaml`, and delete the old
recipient. The store is readable again and re-encrypted for the new machine.

## Adding a secret

1. `sops secrets/homelab.yaml` and add the entry.
2. Declare the target in `hosts/<name>/secrets.nix`.
3. `nix run .#deploy -- <host>`. The app writes the file and restarts the units.

Nothing else: no key on the host, no file to copy by hand.

## If a token is gone

Almost none of these can be read again anywhere; the provider shows the value
once. Recovery means issuing a new one — the useful knowledge is the **scope**,
because a token with the wrong permission fails as an opaque error.

| Credential | Scope needed | To reissue |
| --- | --- | --- |
| Cloudflare (ACME) | Zone → DNS → Edit on `puccia.org`, Zone → Read | Cloudflare → My Profile → API Tokens → Roll |
| Cloudflare (ddns) | Zone → DNS → Edit on `puccia.org` | same, a separate token |
| Proxmox API token | `PVEAuditor` + `VM.*`/`Datastore.AllocateSpace` on `/` | Datacenter → Permissions → API Tokens |
| Backblaze application key | bucket write | B2 → Application Keys |
| Beszel universal token | — | hub → Settings → Tokens |
| SSH private key | — | `pct enter <vmid>`, or change the public half in `modules/base.nix` |

Losing a token is not an outage: the certificate stays valid until renewal, and
ddns only needs its token when the public address changes.

## Reproducing a container

```bash
nix run .#deploy -- <name>
```

That is the whole procedure. The container is created from topology, the system
is deployed, and the secrets are written by the same command. The ledger
([`05-migration-ledger.md`](05-migration-ledger.md)) is then only a history, not
a checklist.

One trap worth remembering: the certificate directory must stay traversable by
the `caddy` user. `install -d -m 0700 /var/lib/acme` leaves Caddy unable to read
its own certificate, and it fails at start with `permission denied`.

## The failure mode to design against

Not "someone stole the token". It is "the token is gone and nobody remembers what
it was allowed to do" — or "the encrypted store is unreadable because the only
key was on the laptop that died". The first is answered by the table above, the
second by the recovery key.
