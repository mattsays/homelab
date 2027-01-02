# PeaNUT, the UPS dashboard, as the upstream image: it is a Next.js app that
# talks to NUT over TCP, and the upstream container is the only packaged
# distribution. SETTINGS_FILE points at /config/settings.yml inside the image,
# which is pre-populated declaratively with the Proxmox node's upsd server.
{
  pkgs,
  ...
}:
let
  settingsFile = pkgs.writeText "peanut-settings.yml" ''
    NUT_SERVERS:
      - HOST: "10.0.46.1"
        PORT: 3493
  '';
in
{
  virtualisation.oci-containers = {
    backend = "podman";

    containers.peanut = {
      # Docker Hub is where PeaNUT publishes; ghcr.io does not have the tags.
      image = "docker.io/brandawg93/peanut:6.2.0";
      ports = [ "3000:3000" ];

      environment = {
        WEB_HOST = "0.0.0.0";
        WEB_PORT = "3000";
        AUTH_DISABLED = "true";
        TZ = "Europe/Rome";
      };

      volumes = [
        "peanut-config:/config"
        "${settingsFile}:/config/settings.yml:ro"
      ];
    };
  };

  networking.firewall.allowedTCPPorts = [ 3000 ];
}
