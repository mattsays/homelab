# Routes owned by this host. They are collected by lib/routes.nix and
# rendered by Caddy: a name declared here must not also be in
# hosts/caddy/routes.nix, or Caddy refuses the whole configuration.
{
  # qui, not the raw WebUI: it is the interface people open, and it talks to
  # 8081 itself. The *arr use 8081 directly, and it stays reachable by IP.
  "qbit.puccia.org" = "10.0.46.231:7476";
  # Prowlarr builds absolute URLs from the request it sees, and behind the proxy
  # it sees plain http: its login redirect would send the browser to http://.
  # Caddy forwards X-Forwarded-Proto, but this instance ignores it, so the
  # Location header is rewritten on the way out.
  "prowlarr.puccia.org" = {
    upstream = "10.0.46.231:9696";
    proxyOptions = ''
      header_down Location ^http:// https://
      # No header games here: Prowlarr decides from the socket address, and in
      # this version "local" means loopback only — which a proxy is not. The way
      # in is the account declared in hosts/downloadarr.
    '';
  };
}
