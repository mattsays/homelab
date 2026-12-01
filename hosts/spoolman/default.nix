{ inputs, ... }:
{
  services.spoolman = {
    enable = true;
    # The module defaults to binding 127.0.0.1; the container is reached by IP.
    listen = "0.0.0.0";
    openFirewall = true;
  };
}
