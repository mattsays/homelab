# Credentials

Every secret lives encrypted in this repository. Each container decrypts **its
own** at activation, with a key that is stable per VMID: recreating a container
does not change its identity, so the same key keeps working.

The deploy app writes one thing only, the host's age key, then hands over to
sops-nix.

## The store

```bash
sops -d secrets/homelab.yaml          # what is inside
sops secrets/homelab.yaml             # edit in place, re-encrypted on save
```

| File | Encrypted for | Contains |
| --- | --- | --- |
| `secrets/homelab.yaml` | the Mac + recovery | `proxmox_token`, used by the deploy app |
| `secrets/hostkeys.yaml` | the Mac + recovery | one age key per VMID |
| `hosts/<svc>/secrets.yaml` | that VMID + the Mac + recovery | the service's own values |
| `secrets/beszel-token.yaml` | every VMID + the Mac + recovery | the agent token and the hub's public key |

The per-service file lands in the service's own module, not in a central table:

```nix
sops.secrets."cloudflare_acme".sopsFile = ./secrets.yaml;
sops.templates."acme.env" = {
  content = "CLOUDFLARE_DNS_API_TOKEN=${config.sops.placeholder."cloudflare_acme"}\n";
  path = "/var/lib/acme/cloudflare.env";
  owner = "root"; group = "acme"; mode = "0440";
  restartUnits = [ "caddy.service" ];
};
```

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

1. `sops hosts/<svc>/secrets.yaml` and add the value.
2. Declare it in that host's `default.nix` with `sops.secrets` + `sops.templates`.
3. `nix run .#deploy -- <host>`. The container decrypts it itself at activation.

To add a host, add its VMID key to `secrets/hostkeys.yaml`, its public key to
`.sops.yaml`, and a `creation_rule` for its file.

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

That is the whole procedure. The container is created from topology, the host
key is written by the deploy, and the container decrypts its secrets on
activation — no manual copy, and no secret that survives a rebuild. The ledger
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
