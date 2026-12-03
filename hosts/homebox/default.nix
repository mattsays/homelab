# Home inventory. Replaces CT 133, keeping the same two hostnames and the same
# OIDC client, so the PocketID callback URL does not change with the move.
#
# The database and the item photos live under /var/lib/homebox; the container is
# persistent because losing them means losing the inventory itself. There is no
# restic repository for it: the container is covered by the PBS backup like the
# rest of the fleet.
{
  config,
  ...
}:
{
  services.homebox = {
    enable = true;

    settings = {
      # The module's defaults assume the upstream image; these are the settings
      # the old container ran with.
      HBOX_WEB_HOST = "0.0.0.0";
      HBOX_WEB_PORT = "3100";
      HBOX_WEB_MAX_FILE_UPLOAD = "10";
      HBOX_LOG_LEVEL = "info";
      HBOX_LOG_FORMAT = "text";
      HBOX_OPTIONS_ALLOW_ANALYTICS = "false";

      # TLS is terminated by Caddy, which also sets X-Forwarded-*.
      HBOX_OPTIONS_TRUST_PROXY = "true";
      HBOX_OPTIONS_HOSTNAME = "home.puccia.org";

      # Same identity provider, same client, same callback: only the container
      # behind the name changes.
      HBOX_OIDC_ENABLED = "true";
      HBOX_OIDC_ISSUER_URL = "https://pocketid.puccia.org";
      HBOX_OIDC_BUTTON_TEXT = "Login with PocketID";
      HBOX_OIDC_AUTO_REDIRECT = "true";
      HBOX_OPTIONS_ALLOW_LOCAL_LOGIN = "false";
    };

    # Passed through systemd credentials, so the client secret is not in the
    # store. The module exports each one as an environment variable.
    secrets = {
      HBOX_OIDC_CLIENT_ID = config.sops.secrets."hbox_oidc_client_id".path;
      HBOX_OIDC_CLIENT_SECRET = config.sops.secrets."hbox_oidc_client_secret".path;
    };
  };

  sops.secrets."hbox_oidc_client_id" = {
    sopsFile = ./secrets.yaml;
    key = "oidc_client_id";
  };

  sops.secrets."hbox_oidc_client_secret" = {
    sopsFile = ./secrets.yaml;
    key = "oidc_client_secret";
  };

  networking.firewall.allowedTCPPorts = [ 3100 ];
}
