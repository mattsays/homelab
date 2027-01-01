# Caddy

One proxy, declared once. The routes live next to the services.

| Where | What |
| --- | --- |
| `hosts/caddy/default.nix` | the **policy**: TLS, trusted proxies, log format, firewall |
| `hosts/<svc>/routes.nix` | the **routing**, pure data |
| `lib/routes.nix` | collects every `routes.nix` over `topology.hosts` |

A service that ships a `routes.nix` is picked up without editing caddy; one
without it (a container that only serves on the LAN) contributes nothing.

## A route

A bare string is the common case:

```nix
{
  "spools.puccia.org" = "10.0.46.200:7912";
}
```

An attrset when the route needs more:

| Field | Goes | Use |
| --- | --- | --- |
| `upstream` | after `reverse_proxy` | the destination |
| `proxyOptions` | inside the `reverse_proxy` block | `transport`, headers, timeouts |
| `vhostOptions` | before it | `redir`, `encode`, `basic_auth` |

```nix
# HTTPS upstream verified by SNI
"pve.puccia.org" = {
  upstream = "https://10.0.46.1:8006";
  proxyOptions = ''
    transport http {
      tls_server_name pve.puccia.org
    }
  '';
};
```

The **policy** stays central: `tls` is added for every vhost, whatever the
route says. Access logs are off on purpose (`logFormat = null`): the
module would otherwise write one file per hostname, and nothing reads
them. Caddy's own errors still reach the journal at level ERROR.

## TLS

The public surface is a few DNAT rules on the node, not this proxy: see
[network.md](network.md).

One wildcard certificate for `*.puccia.org` through ACME **DNS-01** on
Cloudflare — there is no public HTTP endpoint, so the HTTP challenge is not
available. The token is a sops secret, written to `/var/lib/acme/cloudflare.env`
at activation.

## Routes outside the fleet

`hosts/caddy/routes.nix` holds the routes of services that are not NixOS
containers of the fleet: the Proxmox node and PBS.

`pbs` is the special one: its upstream is on the overlay network, and the proxy
reaches it through the WireGuard interface (`wg0`, `10.0.0.7/32`) declared in
`hosts/caddy/default.nix`. The tunnel belongs to this host, so nothing else is
needed to reach `10.0.0.8:8007`; PBS holds its own Let's Encrypt certificate for
`pbs.puccia.org` (ACME DNS-01 via Cloudflare), verified by SNI.
