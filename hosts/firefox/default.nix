# Firefox in a browser-in-a-container (jlesage/firefox), the same shape as the
# old CT 109: the page is noVNC over WebSocket, so Caddy carries it without
# special routing. Started by hand, never at boot.
{
  ...
}:
{
  virtualisation.oci-containers = {
    backend = "podman";

    containers.firefox = {
      image = "docker.io/jlesage/firefox:v26.11.3";
      ports = [ "5800:5800" ];

      # /config holds the Firefox profile copied from CT 109.
      volumes = [ "firefox-config:/config" ];

      environment = {
        TZ = "Europe/Rome";
        DISPLAY_WIDTH = "1280";
        DISPLAY_HEIGHT = "800";
      };

      # Firefox gets unhappy with the default 64 MB of shared memory.
      extraOptions = [ "--shm-size=1g" ];
    };
  };

  networking.firewall.allowedTCPPorts = [ 5800 ];
}
