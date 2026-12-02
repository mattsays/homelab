# Where each secret goes, read by the deploy app.
#
# The values live encrypted in secrets/homelab.yaml and are decrypted on the
# machine that deploys, never on the hosts. The app writes these files only when
# the content changes, then restarts the listed units.
#
# Keep `restart` narrow: a token that never changes must not bounce a service
# on every deploy.
{
  caddy = [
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
  ];

  ddns = [
    {
      key = "cloudflare_ddns";
      var = "CLOUDFLARE_API_TOKEN";
      path = "/var/lib/secrets/cloudflare-ddns.env";
      owner = "root";
      group = "cloudflare-ddns";
      mode = "0440";
      restart = [ "cloudflare-ddns.service" ];
    }
  ];
}
