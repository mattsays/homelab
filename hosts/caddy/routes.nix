# Routes owned by the proxy itself: services that are not NixOS containers of
# the fleet, so there is no hosts/<name>/ directory to put them in. The rest of
# the routing lives next to the service that owns it.
#
# Format: a bare string is the common case; an attrset adds Caddy directives.
#   proxyOptions -> inside the reverse_proxy block (transport, ...)
#   vhostOptions -> before it (redir, encode, ...)
{

  # Infrastructure: Proxmox VE holds its own Let's Encrypt cert for
  # pve.puccia.org and host.puccia.org (ACME DNS-01 via Cloudflare).
  "pve.puccia.org" = {
    upstream = "https://10.0.46.1:8006";
    proxyOptions = ''
      transport http {
        tls_server_name pve.puccia.org
      }
    '';
  };

  # PBS, over the WireGuard interface this host owns (see
  # hosts/caddy/default.nix). The certificate on the PBS side is self-signed,
  # so it is not verified here.
  "pbs.puccia.org" = {
    upstream = "10.0.0.8:8007";
    proxyOptions = ''
      transport http {
        tls_insecure_skip_verify
      }
    '';
  };

}
