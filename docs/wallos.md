# Wallos

Personal subscription tracker at **https://subs.puccia.org** (VMID 227, `10.0.46.227`).

## Stack

- **Image:** `docker.io/bellamy/wallos:6.3.0` via Podman (`virtualisation.oci-containers`)
- **State:** `/var/lib/wallos/db` (SQLite database) and `/var/lib/wallos/logos` (uploaded logos), covered by nightly PBS snapshots
- **Proxy:** Caddy terminates TLS on `subs.puccia.org` and forwards to `10.0.46.227:8282`

## Identity (Kanidm OIDC)

OIDC settings are provisioned declaratively via environment variables in
`hosts/wallos/default.nix` (`OIDC_CLIENT_SECRET` loaded from
`hosts/wallos/secrets.yaml` via sops):

- **Kanidm client:** `wallos` in `hosts/kanidm/default.nix`
- **Callback URL:** `https://subs.puccia.org/index.php`
- **PKCE:** disabled on the Kanidm client (`allowInsecureClientDisablePkce = true`),
  as Wallos v6.3.0 does not send PKCE parameters.
- **SSRF allowlist:** `SSRF_ALLOWLIST=id.puccia.org,ntfy.puccia.org` allows
  Wallos to reach internal LAN endpoints for Kanidm OIDC and `ntfy` notifications.

On first launch, create the initial admin account on the registration screen
using the same email address as your Kanidm account; subsequent logins via
**Kanidm** link automatically by email.

## Automatic Backblaze B2 cost sync

`wallos-b2-sync.timer` runs daily at 05:00 (after the nightly restic backups)
using a dedicated read-only Backblaze B2 Application Key (`b2_key_id` and
`b2_app_key` in `hosts/wallos/secrets.yaml`). It sums stored bytes across all
buckets in the B2 account, subtracts the 10 GB free tier, computes the monthly
cost at `$6/TB/month` plus 22% VAT, and updates the `Backblaze B2` entry's
price and per-bucket breakdown directly in `/var/lib/wallos/db/wallos.db`.

To trigger a manual refresh:

```bash
ssh root@10.0.46.227 'systemctl start wallos-b2-sync.service && journalctl -u wallos-b2-sync -n 5'
```

## Renewal notifications (`ntfy`)

Wallos supports native `ntfy` notifications under **Settings → Notifications → Ntfy**
(host `https://ntfy.puccia.org`, topic `subscriptions`).
