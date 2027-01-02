# PeaNUT, the UPS dashboard, as the upstream image: it is a Next.js app that
# talks to NUT over TCP, and the upstream container is the only packaged
# distribution. SETTINGS_FILE points at /config/settings.yml inside the image,
# rendered from sops with the Proxmox node's upsd server and the scoped
# [peanut] user credentials for safe instant commands (battery tests, beeper).
{
  config,
  ...
}:
{
  users.groups.peanut.gid = 1000;
  users.users.peanut = {
    isSystemUser = true;
    uid = 1000;
    group = "peanut";
  };

  sops.secrets."peanut_password" = {
    sopsFile = ./secrets.yaml;
    key = "peanut_password";
  };

  sops.templates."peanut-settings.yml" = {
    content = ''
      NUT_SERVERS:
        - HOST: "10.0.46.1"
          PORT: 3493
          USERNAME: "peanut"
          PASSWORD: "${config.sops.placeholder."peanut_password"}"
    '';
    path = "/run/peanut/settings.yml";
    owner = "peanut";
    group = "peanut";
    mode = "0400";
    restartUnits = [ "podman-peanut.service" ];
  };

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
        "/run/peanut/settings.yml:/config/settings.yml:ro"
      ];
    };
  };

  networking.firewall.allowedTCPPorts = [ 3000 ];
}
