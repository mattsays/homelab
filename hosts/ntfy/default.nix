# Push notifications for the fleet: every other host may talk to it.
#
# The users and tokens live in /var/lib/ntfy-sh/user.db, so this host is
# persistent. base-url, behind-proxy and upstream ntfy.sh are the settings the
# clients expect.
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

      # auth-file stays at the module default, /var/lib/ntfy-sh/user.db.
      # Access is left read-write, as the clients expect.
    };
  };

  networking.firewall.allowedTCPPorts = [ 2586 ];
}
