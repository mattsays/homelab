# Routes owned by this host. They are collected by lib/routes.nix and
# rendered by Caddy: a name declared here must not also be in
# hosts/caddy/routes.nix, or Caddy refuses the whole configuration.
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
