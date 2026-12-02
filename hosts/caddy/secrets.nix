# The ACME DNS-01 token, written just before Caddy needs it.
[
  {
    key = "cloudflare_acme";
    var = "CLOUDFLARE_DNS_API_TOKEN";
    path = "/var/lib/acme/cloudflare.env";
    owner = "root";
    group = "acme";
    mode = "0440";
    restart = [
      "acme-order-renew-puccia.org.service"
      "caddy.service"
    ];
  }
]
