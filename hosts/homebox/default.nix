# Home inventory, served on its hostnames with a Kanidm OIDC client.
#
# The database and the item photos live under /var/lib/homebox; the container is
# persistent because losing them means losing the inventory itself. Offsite
# backups go to Backblaze B2 with restic.
{
  config,
  pkgs,
  ...
}:
{
  services.homebox = {
    enable = true;

    settings = {
      # The module's defaults assume the upstream image; these are the
      # settings this deployment needs.
      HBOX_WEB_HOST = "0.0.0.0";
      HBOX_WEB_PORT = "3100";
      HBOX_WEB_MAX_FILE_UPLOAD = "10";
      HBOX_LOG_LEVEL = "info";
      HBOX_LOG_FORMAT = "text";
      HBOX_OPTIONS_ALLOW_ANALYTICS = "false";

      # TLS is terminated by Caddy, which also sets X-Forwarded-*.
      HBOX_OPTIONS_TRUST_PROXY = "true";
      HBOX_OPTIONS_HOSTNAME = "home.puccia.org";

      # Kanidm, which is replacing PocketID. The issuer is per client, and the
      # callback (home.puccia.org/api/v1/users/login/oidc/callback) stays the
      # same; on the first login Homebox adopts the existing account by email.
      HBOX_OIDC_ENABLED = "true";
      HBOX_OIDC_ISSUER_URL = "https://id.puccia.org/oauth2/openid/homebox";
      HBOX_OIDC_BUTTON_TEXT = "Login with Kanidm";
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

  # --- offsite backup (Backblaze B2 + restic) ------------------------------
  sops.secrets."b2_key_id".sopsFile = ./secrets.yaml;
  sops.secrets."b2_app_key".sopsFile = ./secrets.yaml;
  sops.secrets."restic_password".sopsFile = ./secrets.yaml;

  sops.templates."homebox-restic.env" = {
    content = ''
      AWS_ACCESS_KEY_ID=${config.sops.placeholder."b2_key_id"}
      AWS_SECRET_ACCESS_KEY=${config.sops.placeholder."b2_app_key"}
    '';
    mode = "0400";
  };

  services.restic.backups.homebox = {
    initialize = true;
    repository = "s3:s3.eu-central-003.backblazeb2.com/puccia-homebox";
    passwordFile = config.sops.secrets."restic_password".path;
    environmentFile = config.sops.templates."homebox-restic.env".path;
    backupPrepareCommand = ''
      install -d -m 0700 /var/backup/homebox
      ${pkgs.sqlite}/bin/sqlite3 /var/lib/homebox/data/homebox.db \
        ".backup '/var/backup/homebox/homebox.db'"
    '';
    paths = [
      "/var/backup/homebox/homebox.db"
      "/var/lib/homebox/api-pepper-secret"
      "/var/lib/homebox/data"
    ];
    exclude = [
      "/var/lib/homebox/data/homebox.db"
      "/var/lib/homebox/data/homebox.db-wal"
      "/var/lib/homebox/data/homebox.db-shm"
    ];
    pruneOpts = [
      "--keep-daily 7"
      "--keep-weekly 4"
      "--keep-monthly 6"
    ];
    timerConfig = {
      OnCalendar = "02:45";
      Persistent = true;
    };
  };

  systemd.services.restic-backups-homebox.onFailure = [
    "backup-notify-failure@%n.service"
  ];

  # Wait briefly for Kanidm OIDC discovery after a node reboot: Homebox only
  # retries 4 times at startup (~9s) and stays locked out of OIDC otherwise.
  systemd.services.homebox.serviceConfig.ExecStartPre = pkgs.writeShellScript "homebox-wait-oidc" ''
    for _ in $(seq 1 30); do
      if ${pkgs.curl}/bin/curl -fsS -m 3 \
        https://id.puccia.org/oauth2/openid/homebox/.well-known/openid-configuration >/dev/null 2>&1; then
        exit 0
      fi
      sleep 2
    done
    echo "homebox-wait-oidc: Kanidm discovery still unreachable after 60s, starting anyway" >&2
  '';

  networking.firewall.allowedTCPPorts = [ 3100 ];
}
