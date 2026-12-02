# Credentials

What exists, who consumes it, and how to get it back. Most of these cannot be
read again anywhere: the provider shows the value once, so "recovery" means
issuing a new one and knowing exactly where it goes.

## Three classes

| Class | Examples | Lost means |
| --- | --- | --- |
| **Reissuable at the provider** | Cloudflare tokens, Proxmox token, Backblaze keys | issue a new one, same scope, paste it in the places below |
| **Readable from the running service** | database passwords, app secrets in `ansible/*/secrets.env` | read them back from the container while it lives; if it is gone too, reset them in the app |
| **Irreplaceable without a side effect** | SSH private key, WireGuard keys, PVE root password | console access through Proxmox, or re-registering peers |

## The map

| Credential | Consumer | Stored | Scope needed | To reissue |
| --- | --- | --- | --- | --- |
| Cloudflare token (ACME) | CT 201, `/var/lib/acme/cloudflare.env` | source: `ansible/caddy/cloudflare.ini` | Zone → DNS → Edit on `puccia.org`, Zone → Read | Cloudflare → My Profile → API Tokens → Roll |
| Cloudflare token (ddns) | CT 202, `/var/lib/secrets/cloudflare-ddns.env` | source: old ddns compose | Zone → DNS → Edit on `puccia.org` | same, a separate token |
| Proxmox API token | the deploy app, `terraform/secrets.tfvars` | never leaves the Mac | `PVEAuditor` + `VM.Allocate`/`VM.Config`/`Datastore.AllocateSpace` on `/` | Datacenter → Permissions → API Tokens → regenerate |
| Backblaze application key | immich, nextcloud backups | `ansible/*/backblaze.env` | bucket write | B2 dashboard → Application Keys |
| SSH private key | the Mac, `~/.ssh/puccia.key` | Mac only; the **public** half is in `modules/base.nix` | — | `pct enter <vmid>`, then add a new public key, or redeploy with a new key in `base.nix` |
| Beszel universal token | all containers, `/var/lib/secrets/beszel-agent.env` | hub UI | — | Beszel → Settings → Tokens, create a new one |
| WireGuard keys | old caddy (CT 121), `wg0` | CT 121 | — | regenerate and re-register the peer |

## Reproducing a container by hand

The order matters: the secrets are needed *before* the service starts, and the
deploy itself needs no secret.

1. `pct create` happens through `nix run` (terranix). The container boots with
   only the SSH key from `base.nix`.
2. Deploy: `nix run .#deploy -- <name>`.
3. Provision the secrets the service reads, then restart it:

```bash
printf 'CLOUDFLARE_DNS_API_TOKEN=%s\n' "$TOKEN" | ssh root@10.0.46.201 '
  umask 077
  install -d -m 0755 /var/lib/acme
  cat > /var/lib/acme/cloudflare.env
  chown root:acme /var/lib/acme/cloudflare.env
  chmod 0440 /var/lib/acme/cloudflare.env
  systemctl restart acme-order-renew-puccia.org.service caddy'
```

The `install -d -m 0755` is not cosmetic: `0700` on `/var/lib/acme` leaves the
directory untraversable for the `caddy` user, and Caddy then fails at start with
`permission denied` on its own certificate.

## What protects what

- **Git** protects the *configuration*: routes, records, container definitions.
  It holds no secret, so it is not a backup of the credentials.
- **The ledger** ([`05-migration-ledger.md`](05-migration-ledger.md)) says which
  file each host needs.
- **This file** says which scope each credential must carry. That is the part
  that actually saves time after a loss: a new Cloudflare token with the wrong
  scope fails with an opaque ACME error, not with "missing permission".

The failure mode to design against is not "someone stole the token". It is
"the token is gone and nobody remembers what it was allowed to do".
