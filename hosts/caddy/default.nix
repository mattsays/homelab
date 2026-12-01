# Central reverse proxy.
#
# Policy lives here, once: TLS, headers, logging, trusted proxies.
# Routing lives next to each service, in hosts/<svc>/routes.nix, and is
# collected below at evaluation time. Adding a hostname to a service therefore
# touches only that service's directory.
{ lib, ... }:
let
  topology = import (../.. + "/topology.nix");
  routesFile = name: ../.. + "/hosts/${name}/routes.nix";
  withRoutes = lib.filter (name: builtins.pathExists (routesFile name)) (
    builtins.attrNames topology.hosts
  );
  allRoutes = lib.foldl' (acc: name: acc // import (routesFile name)) { } withRoutes;
in
{
  services.caddy = {
    enable = true;

    # Policy, declared once for every vhost.
    globalConfig = ''
      servers {
        trusted_proxies static 10.0.46.0/24
      }
    '';

    virtualHosts = lib.mapAttrs (
      hostname: route:
      let
        # Shorthand for the common case, or an attrset when the route needs
        # more: proxyOptions goes inside the reverse_proxy block,
        # vhostOptions before it.
        r =
          if builtins.isString route then
            {
              upstream = route;
            }
          else
            route;
      in
      {
        # One wildcard certificate for the whole domain, renewed by ACME.
        useACMEHost = "puccia.org";
        extraConfig = lib.concatStringsSep "\n" (
          lib.optional (r ? vhostOptions) r.vhostOptions
          ++ [ "reverse_proxy ${r.upstream}" ]
          ++ lib.optional (r ? proxyOptions) "{\n${r.proxyOptions}\n}"
        );
      }
    ) allRoutes;
  };

  # Wildcard certificate through DNS-01: there is no public HTTP endpoint, so
  # the HTTP challenge is not available. The token is not in the store.
  security.acme = {
    acceptTerms = true;
    defaults.email = "certs@puccia.org";
    certs."puccia.org" = {
      domain = "*.puccia.org";
      extraDomainNames = [ "puccia.org" ];
      dnsProvider = "cloudflare";
      environmentFile = "/var/lib/acme/cloudflare.env";
      group = "caddy";
    };
  };

  networking.firewall.allowedTCPPorts = [
    80
    443
  ];
}
