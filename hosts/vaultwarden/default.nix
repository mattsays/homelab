{ config, pkgs, ... }:
{
  services.vaultwarden = {
    enable = true;
    domain = "vw.puccia.org";

    # ADMIN_TOKEN, written by sops-nix: the admin panel stays reachable but the
    # token is not in the store.
    environmentFile = [ config.sops.templates."vaultwarden.env".path ];

    config = {
      # The module binds ::1 by default; the container is reached by IP.
      ROCKET_ADDRESS = "0.0.0.0";
      ROCKET_PORT = 8222;
      ROCKET_LOG = "critical";

      # One person, no public signup: users are invited from the admin panel.
      SIGNUPS_ALLOWED = false;
      INVITATIONS_ALLOWED = true;
    };
  };

  sops.secrets."vaultwarden_admin_token" = {
    sopsFile = ./secrets.yaml;
    key = "admin_token";
  };

  sops.templates."vaultwarden.env" = {
    content = "ADMIN_TOKEN=${config.sops.placeholder."vaultwarden_admin_token"}\n";
    restartUnits = [ "vaultwarden.service" ];
  };

  # Offsite backup. The vault is a SQLite database plus attachments, sends and
  # the RSA key: the database has to be copied with SQLite's own backup API,
  # while the service keeps running.
  sops.secrets."restic_password".sopsFile = ./secrets.yaml;
  sops.secrets."b2_key_id".sopsFile = ./secrets.yaml;
  sops.secrets."b2_app_key".sopsFile = ./secrets.yaml;

  sops.templates."restic.env" = {
    content = ''
      AWS_ACCESS_KEY_ID=${config.sops.placeholder."b2_key_id"}
      AWS_SECRET_ACCESS_KEY=${config.sops.placeholder."b2_app_key"}
    '';
  };

  services.restic.backups.vaultwarden = {
    initialize = true;
    repository = "s3:s3.eu-central-003.backblazeb2.com/puccia-vaultwarden";
    passwordFile = config.sops.secrets."restic_password".path;
    environmentFile = config.sops.templates."restic.env".path;

    backupPrepareCommand = ''
      mkdir -p /var/backup/vaultwarden
      ${pkgs.sqlite}/bin/sqlite3 /var/lib/vaultwarden/db.sqlite3 \
        ".backup '/var/backup/vaultwarden/db.sqlite3'"
    '';

    paths = [
      "/var/backup/vaultwarden/db.sqlite3"
      "/var/lib/vaultwarden/attachments"
      "/var/lib/vaultwarden/sends"
      "/var/lib/vaultwarden/rsa_key.pem"
    ];

    timerConfig = {
      OnCalendar = "daily";
      Persistent = true;
    };

    pruneOpts = [
      "--keep-daily 7"
      "--keep-weekly 4"
      "--keep-monthly 6"
    ];
  };

  networking.firewall.allowedTCPPorts = [ 8222 ];
}
