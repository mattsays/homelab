# Routes owned by this host.
#
# They move here at cutover, one service at a time: until then the same names
# are still in hosts/caddy/routes.nix pointing at CT 105, and a name declared
# in both places makes Caddy refuse the whole configuration.
#
# Cutover step 3 of docs/media.md: uncomment the player, delete it from
# hosts/caddy/routes.nix, then `nix run .#deploy -- caddy playarr`.
#
# 8080 is the web app and the Silo API; 8096 is the Jellyfin-compatible API,
# which no route publishes here (clients reach it on the LAN address).
{
  # "player.puccia.org" = "10.0.46.233:8080";
}