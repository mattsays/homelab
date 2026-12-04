# Neko: a Firefox that runs here and streams its screen over WebRTC, so the
# browser feels local even when the machine is far away.
#
# It is an image and not a package: Neko ships patched Xorg drivers, a Go
# server with plugins and a Vue client — a distribution, not a build. What is
# declared here is the container, its ports and its credentials.
#
# WebRTC media is UDP, so a reverse proxy cannot carry it: the page can come
# from neko.puccia.org, but the video needs a direct path to 10.0.46.218, which
# is what WireGuard or Tailscale provide.
{
  config,
  ...
}:
{
  virtualisation.oci-containers = {
    backend = "podman";

    containers.neko = {
      image = "docker.io/m1k1o/neko:firefox";
      ports = [
        "8080:8080"
        "52000-52010:52000-52010/udp"
      ];

      # The Firefox profile copied from the jlesage container: bookmarks,
      # history and logins survive a container restart.
      volumes = [ "neko-firefox:/home/neko/.mozilla" ];

      environment = {
        TZ = "Europe/Rome";
        NEKO_SCREEN = "1280x720@30";
        # The address the browser's ICE candidates advertise: the container's
        # own, which the VPN clients can reach.
        NEKO_NAT1TO1 = "10.0.46.218";
        NEKO_EPR = "52000-52010";
      };

      # The two passwords stay out of the store: they arrive as an env file
      # rendered from sops.
      environmentFiles = [ config.sops.templates."neko.env".path ];

      extraOptions = [ "--shm-size=1g" ];
    };
  };

  sops.secrets."neko_password" = {
    sopsFile = ./secrets.yaml;
    key = "password";
    mode = "0400";
  };

  sops.secrets."neko_password_admin" = {
    sopsFile = ./secrets.yaml;
    key = "admin_password";
    mode = "0400";
  };

  sops.templates."neko.env" = {
    content = ''
      NEKO_PASSWORD=${config.sops.placeholder."neko_password"}
      NEKO_PASSWORD_ADMIN=${config.sops.placeholder."neko_password_admin"}
    '';
    mode = "0400";
  };

  networking.firewall.allowedTCPPorts = [ 8080 ];
  networking.firewall.allowedUDPPortRanges = [
    {
      from = 52000;
      to = 52010;
    }
  ];
}
