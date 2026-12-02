# Central reverse proxy.
#
# Policy lives here, once: TLS, headers, logging, trusted proxies.
# Routing lives next to each service, in hosts/<svc>/routes.nix, and is
# collected below at evaluation time. Adding a hostname to a service therefore
# touches only that service's directory.
{ lib, config, ... }:
let
  topology = import (../.. + "/topology.nix");
  allRoutes = import (../../lib/routes.nix) { inherit lib topology; };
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

  # Encrypted in hosts/caddy/secrets.yaml for this VMID's key: the container
  # decrypts it at activation, through the key the deploy writes.
  sops.secrets."cloudflare_acme".sopsFile = ./secrets.yaml;

  sops.templates."acme.env" = {
    content = "CLOUDFLARE_DNS_API_TOKEN=${config.sops.placeholder."cloudflare_acme"}\n";
    path = "/var/lib/acme/cloudflare.env";
    owner = "root";
    group = "acme";
    mode = "0440";
    restartUnits = [
      "acme-order-renew-puccia.org.service"
      "caddy.service"
    ];
  };
}
