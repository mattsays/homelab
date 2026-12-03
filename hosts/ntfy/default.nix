# Push notifications for the fleet: every other host may talk to it.
#
# The old container (CT 103) kept real users and tokens in /var/lib/ntfy/user.db,
# so this one is persistent and that file is copied in after the first boot. The
# settings mirror its server.yml: same base-url, behind-proxy, upstream ntfy.sh.
{
  ...
}:
{
  services.ntfy-sh = {
    enable = true;

    settings = {
      # Needed for the links ntfy builds itself and for the iOS relay topic.
      base-url = "https://ntfy.puccia.org";

      # The module binds [::1] by default; the container is reached by IP.
      listen-http = "0.0.0.0:2586";

      # Caddy is the only peer and sets X-Forwarded-For; without this the
      # client address is the proxy's and every rate limit sees one client.
      behind-proxy = true;

      upstream-base-url = "https://ntfy.sh";
      cache-duration = "48h";

      # auth-file stays at the module default, /var/lib/ntfy-sh/user.db, which
      # is where the old database is copied. Access is left as read-write by
      # default, the same policy the old instance ran with.
    };
  };

  networking.firewall.allowedTCPPorts = [ 2586 ];
}
