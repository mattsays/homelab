# Immich: the photo library and its database.
#
# The media directory is a mount point of its own (see topology.nix) and is
# deliberately out of PBS: the photos and the database dumps travel to
# Backblaze with restic, while the Proxmox snapshot only carries the system and
# the live database.
{
  config,
  pkgs,
  ...
}:
{
  services.immich = {
    enable = true;
    mediaLocation = "/mnt/cloud/library";
    # Listen on all interfaces: the proxy is a different machine.
    host = "0.0.0.0";
    openFirewall = true;

    settings.server.externalDomain = "https://photos.puccia.org";

    settings.oauth = {
      enabled = true;
      issuerUrl = "https://id.puccia.org/oauth2/openid/immich";
      clientId = "immich";
      # The module replaces _secret with the file content at start, so the
      # client secret never lands in config.json on disk.
      clientSecret._secret = config.sops.secrets."immich_oidc_client_secret".path;
      scope = "openid email profile";
      # Kanidm signs its ID tokens with ES256; Immich defaults to RS256 and
      # rejects the token otherwise.
      signingAlgorithm = "ES256";
      buttonText = "Login with Kanidm";
      autoLaunch = false;
      autoRegister = true;
    };

    # Only Kanidm logs in. The recovery is one command on the container:
    # `immich-admin enable-password-login`.
    settings.passwordLogin.enabled = false;
  };

  # The library is a Proxmox mount point: do not start before it is there.
  systemd.services.immich-server.unitConfig.RequiresMountsFor = [ "/mnt/cloud/library" ];

  # --- offsite backup -----------------------------------------------------
  # Same repository and policy as the old container: a logical dump of the
  # database inside the library, then restic to the B2 bucket. Thumbs and
  # encoded videos are skipped because they are rebuilt from the originals.
  sops.secrets."immich_oidc_client_secret" = {
    sopsFile = ./secrets.yaml;
    key = "oidc_client_secret";
  };

  sops.secrets."immich_b2_access_key" = {
    sopsFile = ./secrets.yaml;
    key = "b2_access_key";
  };
  sops.secrets."immich_b2_secret_key" = {
    sopsFile = ./secrets.yaml;
    key = "b2_secret_key";
  };
  sops.secrets."immich_restic_repository" = {
    sopsFile = ./secrets.yaml;
    key = "restic_repository";
  };
  sops.secrets."immich_restic_password" = {
    sopsFile = ./secrets.yaml;
    key = "restic_password";
  };

  sops.templates."immich-backup.env" = {
    content = ''
      AWS_ACCESS_KEY_ID=${config.sops.placeholder."immich_b2_access_key"}
      AWS_SECRET_ACCESS_KEY=${config.sops.placeholder."immich_b2_secret_key"}
      RESTIC_REPOSITORY=${config.sops.placeholder."immich_restic_repository"}
      RESTIC_PASSWORD=${config.sops.placeholder."immich_restic_password"}
    '';
    mode = "0400";
  };

  # Immich has no group-to-role mapping: the admin flag is a column on the
  # user row. Re-assert it at boot so a restored database cannot hand the
  # library back without an administrator.
  systemd.services.immich-admin-grant = {
    description = "Immich: keep the library owner an administrator";
    after = [ "postgresql.service" ];
    requires = [ "postgresql.service" ];
    wantedBy = [ "multi-user.target" ];
    path = [ config.services.postgresql.package ];
    serviceConfig = {
      Type = "oneshot";
      User = "postgres";
    };
    script = ''
      psql -d immich -c "UPDATE public.\"user\" SET \"isAdmin\" = true WHERE email = 'mattia.sicoli@gmail.com' AND NOT \"isAdmin\""
    '';
  };

  systemd.tmpfiles.rules = [
    "d /var/cache/restic 0700 root root -"
    "d /mnt/cloud/library/database-backup 0755 root root -"
  ];

  systemd.services.immich-backup = {
    description = "Immich: database dump and Backblaze backup";
    after = [
      "network-online.target"
      "postgresql.service"
    ];
    wants = [ "network-online.target" ];
    requires = [ "postgresql.service" ];
    path = [
      pkgs.coreutils
      pkgs.curl
      pkgs.postgresql
      pkgs.restic
      pkgs.util-linux
    ];
    environment.RESTIC_CACHE_DIR = "/var/cache/restic";

    serviceConfig = {
      Type = "oneshot";
      EnvironmentFile = config.sops.templates."immich-backup.env".path;
    };

    script = ''
      set -euo pipefail

      dump=/mnt/cloud/library/database-backup/immich-database.dump
      runuser -u postgres -- pg_dump -Fc --no-owner immich > "$dump"

      # --host keeps the snapshot group identical to the old container's, so
      # the new backups land in the same retention group.
      restic backup --host immich /mnt/cloud/library \
        --exclude /mnt/cloud/library/thumbs \
        --exclude /mnt/cloud/library/encoded-video

      curl -fsS -m 10 -H "Title: Immich backup" -d "dump and snapshot done" \
        https://ntfy.puccia.org/immich || true
    '';
  };

  systemd.timers.immich-backup = {
    wantedBy = [ "timers.target" ];
    timerConfig.onCalendar = "*-*-* 03:00:00";
  };

  # Pruning is its own weekly job: it touches the whole repository, and there
  # is no reason to pay for that every night.
  systemd.services.immich-prune = {
    description = "Immich: forget old Backblaze snapshots and prune";
    after = [ "network-online.target" ];
    wants = [ "network-online.target" ];
    path = [ pkgs.restic ];
    environment.RESTIC_CACHE_DIR = "/var/cache/restic";
    serviceConfig = {
      Type = "oneshot";
      EnvironmentFile = config.sops.templates."immich-backup.env".path;
    };
    script = ''
      set -euo pipefail
      restic forget --keep-weekly 8 --keep-monthly 12 --prune
    '';
  };

  systemd.timers.immich-prune = {
    wantedBy = [ "timers.target" ];
    timerConfig.onCalendar = "Sun *-*-* 04:00:00";
  };
}
