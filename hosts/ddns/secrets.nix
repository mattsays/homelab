[
  {
    key = "cloudflare_ddns";
    var = "CLOUDFLARE_API_TOKEN";
    path = "/var/lib/secrets/cloudflare-ddns.env";
    owner = "root";
    group = "cloudflare-ddns";
    mode = "0440";
    restart = [ "cloudflare-ddns.service" ];
  }
]
