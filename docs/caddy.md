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
# HTTPS upstream with a self-signed certificate
"pve.puccia.org" = {
  upstream = "https://10.0.46.1:8006";
  proxyOptions = ''
    transport http {
      tls_insecure_skip_verify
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

## Legacy routes

The routes of services that are not NixOS hosts yet live in
`hosts/caddy/routes.nix` and point at the old containers.

`pbs` is the exception: its upstream is on the overlay network, and the proxy
reaches it through the WireGuard interface declared in
`hosts/caddy/default.nix` — the same address (`10.0.0.7`), peer and keepalive
the old container carried. That is why the old proxy is no longer needed for
it.
