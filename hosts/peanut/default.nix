# PeaNUT, the UPS dashboard, as the upstream image: it is a Next.js app that
# talks to NUT over TCP, and the upstream container is the only packaged
# distribution. The settings live in the browser, so the volume only keeps the
# small config the image writes at start.
{
  ...
}:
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

      volumes = [ "peanut-config:/app/config" ];
    };
  };

  networking.firewall.allowedTCPPorts = [ 3000 ];
}
