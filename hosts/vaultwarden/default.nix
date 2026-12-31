{ config, pkgs, ... }:
let
  repository = "s3:s3.eu-central-003.backblazeb2.com/puccia-vaultwarden";

  # The restore is a command, not a page of instructions: it reads the
  # credentials sops already wrote on this host, checks the snapshot before
  # touching anything, and keeps the old database aside.
  restore = pkgs.writeShellApplication {
    name = "vaultwarden-restore";
    runtimeInputs = [
      pkgs.restic
      pkgs.sqlite
      pkgs.systemd
      pkgs.coreutils
    ];
    text = ''
      snapshot="''${1:-}"
      if [ -z "$snapshot" ]; then
        echo "uso: vaultwarden-restore <snapshot-id|latest>" >&2
        exit 1
      fi

      set -a
      # shellcheck disable=SC1091
      . /run/secrets/rendered/restic.env
      set +a
      RESTIC_PASSWORD="$(cat /run/secrets/restic_password)"
      export RESTIC_PASSWORD
      export RESTIC_REPOSITORY="${repository}"

      # A systemd unit has no $HOME, and restic wants a cache directory.
      RESTIC_CACHE_DIR=/var/cache/vaultwarden-restore
      mkdir -p "$RESTIC_CACHE_DIR"
      export RESTIC_CACHE_DIR

      tmp="$(mktemp -d)"
      trap 'rm -rf "$tmp"' EXIT

      echo "restoring snapshot $snapshot"
      restic restore "$snapshot" --target "$tmp"

      db="$tmp/var/backup/vaultwarden/db.sqlite3"
      if [ ! -f "$db" ]; then
        echo "the snapshot has no database" >&2
        exit 1
      fi

      # Refuse to overwrite a good vault with a broken snapshot.
      check="$(sqlite3 "$db" 'pragma integrity_check;')"
      if [ "$check" != "ok" ]; then
        echo "restored database is not valid: $check" >&2
        exit 1
      fi

      users="$(sqlite3 "$db" 'select count(*) from users;')"
      ciphers="$(sqlite3 "$db" 'select count(*) from ciphers;')"
      echo "snapshot is valid: $users users, $ciphers credentials"

      systemctl stop vaultwarden.service

      stamp="$(date +%Y%m%d-%H%M%S)"
      if [ -f /var/lib/vaultwarden/db.sqlite3 ]; then
        mv /var/lib/vaultwarden/db.sqlite3 "/var/lib/vaultwarden/db.sqlite3.before-$stamp"
      fi
      # A journal left next to a restored database would be replayed over it.
      rm -f /var/lib/vaultwarden/db.sqlite3-wal /var/lib/vaultwarden/db.sqlite3-shm

      install -m 0600 -o vaultwarden -g vaultwarden "$db" /var/lib/vaultwarden/db.sqlite3
      for dir in attachments sends; do
        mkdir -p "/var/lib/vaultwarden/$dir"
        cp -a "$tmp/var/lib/vaultwarden/$dir/." "/var/lib/vaultwarden/$dir/"
      done
      install -m 0600 -o vaultwarden -g vaultwarden \
        "$tmp/var/lib/vaultwarden/rsa_key.pem" /var/lib/vaultwarden/rsa_key.pem

      chown -R vaultwarden:vaultwarden /var/lib/vaultwarden
      systemctl start vaultwarden.service
      echo "restored; old database kept as db.sqlite3.before-$stamp"
    '';
  };
in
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
    inherit repository;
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

  systemd.services.restic-backups-vaultwarden.onFailure = [
    "backup-notify-failure@%n.service"
  ];

  environment.systemPackages = [ restore pkgs.restic pkgs.sqlite ];

  # Restoring is a one-off action, so it is a unit: `systemctl start
  # vaultwarden-restore@latest` (or an explicit snapshot id).
  systemd.services."vaultwarden-restore@" = {
    description = "Restore vaultwarden from a restic snapshot";
    serviceConfig = {
      Type = "oneshot";
      ExecStart = "${restore}/bin/vaultwarden-restore %i";
    };
  };

  networking.firewall.allowedTCPPorts = [ 8222 ];
}
