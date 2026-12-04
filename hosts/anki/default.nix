# Anki sync server, the one that ships with Anki itself. The legacy container
# ran the same protocol from the Python tree, so the per-user directory layout
# is unchanged and the data is copied as is.
{
  config,
  ...
}:
{
  services.anki-sync-server = {
    enable = true;

    # Caddy reaches it by IP; the module defaults to localhost.
    address = "0.0.0.0";
    port = 8080;
    openFirewall = true;

    users = [
      {
        username = "mattia";
        # systemd reads the file as root and passes it to the service as a
        # credential, so the password is not in the store nor in the unit.
        passwordFile = config.sops.secrets."anki_password".path;
      }
    ];
  };

  sops.secrets."anki_password" = {
    sopsFile = ./secrets.yaml;
    key = "password";
    mode = "0400";
  };
}
