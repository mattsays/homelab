# Routes owned by the proxy itself: services that have not been migrated yet,
# so there is no hosts/<name>/ directory to put them in. They point at the old
# containers and move out of here one at a time, as each service becomes a
# NixOS host with its own routes.nix.
#
# Format: a bare string is the common case; an attrset adds Caddy directives.
#   proxyOptions -> inside the reverse_proxy block (transport, ...)
#   vhostOptions -> before it (redir, encode, ...)
{

  # Infrastructure
  "pve.puccia.org" = {
    upstream = "10.0.46.1:8006";
    proxyOptions = ''
      transport http {
        tls_insecure_skip_verify
      }
    '';
  };

  # Media (the old CT 105 block is gone with the container)
  "music.puccia.org" = "10.0.46.126:8080";
  "fiestarr.puccia.org" = "10.0.46.126:5274";
  "navidrome.puccia.org" = "10.0.46.126:4533";

  # PBS, over the WireGuard interface this host now owns (see
  # hosts/caddy/default.nix): the same overlay address and peer the old proxy
  # carried in /etc/wireguard/wg0.conf. The certificate on the PBS side is
  # self-signed, so it is not verified here.
  "pbs.puccia.org" = {
    upstream = "10.0.0.8:8007";
    proxyOptions = ''
      transport http {
        tls_insecure_skip_verify
      }
    '';
  };

}
