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
    upstream = "https://10.0.46.1:8006";
    proxyOptions = ''
      transport http {
        tls_server_name {http.request.host}
        tls_insecure_skip_verify
      }
    '';
  };
  "pihole.puccia.org" = {
    upstream = "10.0.46.101:80";
    vhostOptions = ''
      encode zstd gzip
      redir / /admin{uri}
    '';
  };
  "pocketid.puccia.org" = "10.0.46.104:1411";
  "ldap.puccia.org" = "10.0.46.100:17170";
  "wg.puccia.org" = "10.0.46.120:10086";
  "lan.puccia.org" = "10.0.46.110:8840";
  "fast.puccia.org" = "10.0.46.111:5216";
  "metrics.puccia.org" = "10.0.46.107:3000";
  "vw.puccia.org" = "10.0.46.117:8000";
  "ntfy.puccia.org" = "10.0.46.103";
  "smart.puccia.org" = "10.0.46.118:8080";
  "nut.puccia.org" = "10.0.46.135:3000";

  # Media
  "sync.puccia.org" = "10.0.46.105:8384";
  "requests.puccia.org" = "10.0.46.105:5055";
  "player.puccia.org" = "10.0.46.105:8096";
  "suggestarr.puccia.org" = "10.0.46.105:5000";
  "prowlarr.puccia.org" = "10.0.46.105:9696";
  "sonarr.puccia.org" = "10.0.46.105:8989";
  "radarr.puccia.org" = "10.0.46.105:7878";
  "mediadash.puccia.org" = "10.0.46.105:8048";
  "kapowarr.puccia.org" = "10.0.46.105:5656";
  "reader.puccia.org" = "10.0.46.105:25600";
  "bazarr.puccia.org" = "10.0.46.105:6767";
  "qbit.puccia.org" = "10.0.46.105:7476";
  "ytdl.puccia.org" = "10.0.46.105:8082";
  "downloads.puccia.org" = "10.0.46.105:8084";
  "questarr.puccia.org" = "10.0.46.105:5000";
  "games.puccia.org" = "10.0.46.105:5000";
  "music.puccia.org" = "10.0.46.126:8080";
  "fiestarr.puccia.org" = "10.0.46.126:5274";
  "navidrome.puccia.org" = "10.0.46.126:4533";

  # Apps
  "photos.puccia.org" = "10.0.46.119:2283";
  "cloud.puccia.org" = "10.0.46.124:11000";
  "couchdb.puccia.org" = "10.0.46.114:5984";
  "romm.puccia.org" = "10.0.46.127";
  "grocy.puccia.org" = "10.0.46.129:9283";
  "resume.puccia.org" = "10.0.46.131:3000";
  "inventory.puccia.org" = "10.0.46.133:3100";
  "home.puccia.org" = "10.0.46.133:3100";
  "plants.puccia.org" = "10.0.46.102:3000";
  "plantsapi.puccia.org" = "10.0.46.102:8080";
  "firefox.puccia.org" = "10.0.46.109:5800";
  "anki.puccia.org" = {
    upstream = "10.0.46.139:8080";
    proxyOptions = ''
      transport http {
        read_buffer 512k
      }
    '';
  };
  "dec.puccia.org" = "10.0.46.141:11434";
  "code.puccia.org" = "10.0.46.140:3000";
  "search.puccia.org" = "10.0.46.142:8888";

  # Temporary: chained through the old caddy, .121, which has the links this
  # proxy lacks. pbs and pvebackups need the WireGuard tunnel that lives inside
  # CT 121; muos needs a tailnet, and CT 121 is on Tailscale.
  # Remove these three once the new proxy owns those links.
  "pbs.puccia.org" = {
    upstream = "https://10.0.46.121:443";
    proxyOptions = ''
      transport http {
        # The old proxy picks the vhost by SNI, and the upstream here is an IP:
        # without this the handshake has no matching certificate.
        tls_server_name {http.request.host}
        tls_insecure_skip_verify
      }
    '';
  };
  "pvebackups.puccia.org" = {
    upstream = "https://10.0.46.121:443";
    proxyOptions = ''
      transport http {
        tls_server_name {http.request.host}
        tls_insecure_skip_verify
      }
    '';
  };
  "muos.puccia.org" = {
    upstream = "https://10.0.46.121:443";
    proxyOptions = ''
      transport http {
        tls_server_name {http.request.host}
        tls_insecure_skip_verify
      }
    '';
  };

  # spools.puccia.org lives in hosts/spoolman/routes.nix, pointing at CT 200.
}
