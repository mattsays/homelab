# Caddy and the routes

One proxy, declared once. The routes live next to the services.

## Layout

| Where | What |
| --- | --- |
| `hosts/caddy/default.nix` | the **policy**: TLS, trusted proxies, log format, firewall |
| `hosts/<svc>/routes.nix` | the **routing**: `{ "hostname" = "upstream"; }` |

`routes.nix` is pure data — no function arguments, no module system. The caddy
host imports every service's file at evaluation time:

```nix
withRoutes = lib.filter (n: builtins.pathExists (../.. + "/hosts/${n}/routes.nix"))
  (builtins.attrNames topology.hosts);
allRoutes = lib.foldl' (acc: n: acc // import (../.. + "/hosts/${n}/routes.nix")) { } withRoutes;
```

So adding a hostname touches only the service's directory, and adding a service
that ships a `routes.nix` is picked up without editing caddy. A service without
one (a container that only serves on the LAN) simply contributes nothing.

## What the generated config looks like

```caddyfile
{
	servers { trusted_proxies static 10.0.46.0/24 }
	log { level ERROR }
}

spools.puccia.org {
	tls /var/lib/acme/puccia.org/cert.pem /var/lib/acme/puccia.org/key.pem
	log { output file /var/log/caddy/access-spools.puccia.org.log }
	reverse_proxy 10.0.46.200:7912
}
```

The `tls` line comes from `useACMEHost = "puccia.org"`, which is set once for
every vhost in `lib.mapAttrs`.

## TLS

One wildcard certificate for `*.puccia.org` through ACME **DNS-01** on
Cloudflare: there is no public HTTP endpoint, so the HTTP challenge is not
available.

The API token is not in the store. It must exist on the container as
`/var/lib/acme/cloudflare.env`:

```
CLOUDFLARE_DNS_API_TOKEN=...
```

Until it does, `security.acme` installs a **self-signed placeholder** (minica) so
the vhost still serves, and `acme-order-renew-puccia.org.service` fails on the
next attempt. That is the state the pilot started in.

## Cutover from the old caddy

The old proxy is CT 121 at `10.0.46.121` and everything reaches it through one
DNS record: `net.puccia.org`. The switch is therefore:

1. put the Cloudflare token on the new container and confirm a real certificate;
2. change the `net.puccia.org` A record in Pi-hole from `10.0.46.121` to
   `10.0.46.201`;
3. keep CT 121 stopped for a few days, then destroy it.

Nothing else moves: the service hostnames are all CNAMEs to `net.puccia.org`,
so they follow that one A record.
