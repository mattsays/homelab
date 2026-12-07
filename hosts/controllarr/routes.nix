# Routes owned by this host.
#
# They move here at cutover, one service at a time: until then the same names
# are still in hosts/caddy/routes.nix pointing at CT 105, and a name declared
# in both places makes Caddy refuse the whole configuration.
#
# Cutover step 4 of docs/media.md: uncomment all three, delete them from
# hosts/caddy/routes.nix, then `nix run .#deploy -- caddy controllarr`.
{
  # Both build absolute URLs from the request they see, and behind the proxy it
  # is plain http: the login redirect would send the browser to http://.
  "sonarr.puccia.org" = {
    upstream = "10.0.46.232:8989";
    proxyOptions = ''
      header_down Location ^http:// https://
    '';
  };
  "radarr.puccia.org" = {
    upstream = "10.0.46.232:7878";
    proxyOptions = ''
      header_down Location ^http:// https://
    '';
  };
}
