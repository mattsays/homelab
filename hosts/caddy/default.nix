# Central reverse proxy.
#
# Policy lives here, once: TLS, headers, trusted proxies.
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

        # No access logs: the module's default would write
        # /var/log/caddy/access-<name>.log for every vhost. The lab is private
        # and the journal still carries Caddy's own errors (globalConfig sets
        # level ERROR).
        logFormat = null;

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
      # Same reason as the identity provider: the zone's NS is our own dnsmasq.
      dnsAuthoritativePropagationCheck = false;
    };
  };

  # Same reason as the identity provider: lego looks for the zone through a SOA
  # query, and our dnsmasq has no SOA for puccia.org. The renewal runs with a
  # public resolver instead of the lab's.
  environment.etc."resolv-lego.conf".text = ''
    nameserver 1.1.1.1
    nameserver 9.9.9.9
  '';

  systemd.services."acme-order-renew-puccia.org".serviceConfig.BindReadOnlyPaths = lib.mkAfter [
    "/etc/resolv-lego.conf:/etc/resolv.conf"
  ];

  networking.firewall.allowedTCPPorts = [
    80
    443
  ];

  # The PBS link, copied from the old proxy (CT 121): the overlay address,
  # the peer and the keepalive were in its /etc/wireguard/wg0.conf. Without
  # this interface pbs.puccia.org has no route to 10.0.0.8 and returns 502.
  sops.secrets."wg_private_key" = {
    sopsFile = ./secrets.yaml;
    key = "wg_private_key";
  };

  networking.wireguard.interfaces.wg0 = {
    ips = [ "10.0.0.7/32" ];
    mtu = 1420;
    privateKeyFile = config.sops.secrets."wg_private_key".path;

    peers = [
      {
        publicKey = "RlOW6WoAFLwp58XkCkgya8UlPGlVdCLLhoTbSGP/cgA=";
        allowedIPs = [ "10.0.0.0/24" ];
        endpoint = "10.0.46.120:51820";
        # The link is idle most of the time; without this the NAT entry on the
        # peers in front of the WireGuard container expires.
        persistentKeepalive = 21;
      }
    ];
  };

  # Caddy can start before the tunnel exists; it only matters the moment a
  # request for a PBS name arrives, but ordering avoids a 502 at boot.
  systemd.services.caddy.after = [ "wireguard-wg0.service" ];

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
