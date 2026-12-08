# Routes owned by this host. They are collected by lib/routes.nix and
# rendered by Caddy: a name declared here must not also be in
# hosts/caddy/routes.nix, or Caddy refuses the whole configuration.
#
# 8080 is the web app and the Silo API; 8096 is the Jellyfin-compatible API,
# which no route publishes here (clients reach it on the LAN address).
{
  "player.puccia.org" = "10.0.46.233:8080";
}