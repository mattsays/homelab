# Routes owned by the proxy itself: infrastructure that is not a host of this
# fleet, so there is no hosts/<name>/ directory to put them in.
#
# Format: a bare string is the common case; an attrset adds Caddy directives.
#   proxyOptions -> inside the reverse_proxy block (transport, headers, ...)
#   vhostOptions -> before it (redir, encode, ...)
{
  # Proxmox itself: HTTPS with a self-signed certificate.
  "pve.puccia.org" = {
    upstream = "https://10.0.46.1:8006";
    proxyOptions = ''
      transport http {
        tls_insecure_skip_verify
      }
    '';
  };

  # Pi-hole serves its admin UI under /admin.
  "pihole.puccia.org" = {
    upstream = "10.0.46.101:80";
    vhostOptions = ''
      encode zstd gzip
      redir / /admin{uri}
    '';
  };
}
