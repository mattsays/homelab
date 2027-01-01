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
  Wallos to reach internal LAN endpoints for Kanidm OIDC and `ntfy` webhooks.

On first launch, create the initial admin account on the registration screen
using the same email address as your Kanidm account; subsequent logins via
**Kanidm** link automatically by email.

## Renewal notifications (`ntfy`)

In Wallos **Settings → Notifications → Webhook**, point the webhook URL at
`https://ntfy.puccia.org/subscriptions` (or any topic of your choice) to receive
payment reminders.
