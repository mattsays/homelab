# Static course hub (Courses repo), served by nginx.
#
# Caddy terminates TLS and forwards to port 80. The content is not in the Nix
# store: Courses/publish.sh rsyncs each build into /srv/courses/releases/<ts>
# and atomically switches the /srv/courses/current symlink.
{ pkgs, ... }:
{
  services.nginx = {
    enable = true;
    recommendedOptimisation = true;

    virtualHosts."courses.puccia.org" = {
      root = "/srv/courses/current";
      locations = {
        "/" = {
          tryFiles = "$uri $uri/ =404";
        };

        # Build assets carry a content hash in the name: the URL changes when
        # the bytes do, so they can be cached forever.
        "~ ^/(hub-assets|[^/]+/assets)/" = {
          extraConfig = ''
            add_header Cache-Control "public, max-age=31536000, immutable";
          '';
        };

        # Entry points and JSON payloads are read on every visit. Keep them in
        # the cache, but revalidate them (ETag → 304) before use, so a publish
        # shows up at the next plain reload.
        "~ /index\\.html$" = {
          extraConfig = ''
            add_header Cache-Control "no-cache";
          '';
        };
        "~ \\.json$" = {
          extraConfig = ''
            add_header Cache-Control "no-cache";
          '';
        };
      };
    };
  };

  # rsync is the receiver for publish.sh; the other tools are base utilities
  # already present on NixOS.
  environment.systemPackages = [ pkgs.rsync ];

  systemd.tmpfiles.rules = [
    "d /srv/courses 0755 root root -"
    "d /srv/courses/releases 0755 root root -"
  ];

  networking.firewall.allowedTCPPorts = [ 80 ];
}
