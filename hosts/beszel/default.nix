{ ... }:
{
  # Hub: web UI, SQLite with the metrics history, and the system registry.
  services.beszel.hub = {
    enable = true;
    # The module listens on 127.0.0.1 by default; the container is reached by IP.
    host = "0.0.0.0";
    port = 8090;

    environment = {
      DISABLE_PASSWORD_AUTH="true";
      USER_CREATION="true";
    };

  };

  networking.firewall.allowedTCPPorts = [ 8090 ];
}
