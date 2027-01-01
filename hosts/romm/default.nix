# RomM: the ROM library, the metadata scraped for it and the saves uploaded
# from the browser.
#
# The native package: gunicorn, the RQ worker and scheduler, the library
# watcher, nginx for the frontend and the downloads, PostgreSQL and Redis, all
# as systemd units in one container.
#
# Only the library lives on the 100 GB volume. Covers, saves and the database
# are on the container's root filesystem, which is what the PBS snapshot saves.
{
  config,
  lib,
  pkgs,
  ...
}:
{
  services.romm = {
    enable = true;

    # nginx serves the frontend, the streamed downloads and the /decode
    # endpoint; Caddy terminates TLS and forwards here.
    nginx.virtualHost = "romm.puccia.org";

    # Provider credentials and the OIDC client secret. RomM reads them from the
    # environment only (it has no NixOS option for them), and the module's
    # environmentFile is the option for exactly that — one file, never in the
    # store.
    environmentFile = config.sops.secrets."romm_env".path;

    # Non-secret settings: the module's documented channel for RomM's
    # environment variables.
    extraEnvironment = {
      # TLS ends at Caddy, so the module cannot infer the public URL from the
      # nginx vhost: state it, or the links RomM builds come out as http://.
      ROMM_BASE_URL = "https://romm.puccia.org";
      ROMM_SESSION_SECURE_COOKIE = "true";

      # RomM defaults these three off: without the flags those providers are
      # never queried.
      HASHEOUS_API_ENABLED = "true";
      PLAYMATCH_API_ENABLED = "true";
      HLTB_API_ENABLED = "true";

      # Kanidm, like every other application in the fleet. The issuer is per
      # client and the callback is the one RomM serves; Kanidm compares it
      # character by character.
      OIDC_ENABLED = "true";
      OIDC_PROVIDER = "Kanidm";
      OIDC_CLIENT_ID = "romm";
      OIDC_REDIRECT_URI = "https://romm.puccia.org/api/oauth/openid";
      OIDC_SERVER_APPLICATION_URL = "https://id.puccia.org/oauth2/openid/romm";

      # Only people who already have an account may use it. Adding someone is
      # an invitation; a first login does not create an account.
      OIDC_ALLOW_REGISTRATION = "false";

      # Kanidm is the only way in. The recovery, if OIDC ever breaks, is this
      # file: remove the line and deploy. The password hash stays in the
      # database, it is simply not offered.
      DISABLE_USERPASS_LOGIN = "true";
    };
  };

  # Work around nixpkgs' romm-5.4.1 wrapper only listening on `high default low`:
  # RomM 5.4.1 routes library scans to the `scans` queue (and streaming jobs to
  # `streaming`), refusing scans with "No scan worker is listening" otherwise.
  systemd.services.romm-worker.serviceConfig.ExecStart = lib.mkForce (
    "${config.services.romm.package}/bin/romm-worker scans streaming"
  );

  # Pin romm UID/GID so they always match PUID/PGID passed to ROMarr and
  # Compressatorium across container rebuilds.
  users.users.romm.uid = 994;
  users.groups.romm.gid = 993;

  # The module fixes the library at ${dataDir}/library; the 100 GB volume is
  # attached at /mnt/roms (topology.nix) and bound there.
  fileSystems."/var/lib/romm/library" = {
    device = "/mnt/roms/library";
    fsType = "none";
    options = [ "bind" ];
  };

  # The file holds the provider keys, the session secret and the OIDC client
  # secret, as the VAR=value lines systemd reads.
  sops.secrets."romm_env" = {
    sopsFile = ./secrets.yaml;
    key = "env";
  };

  # ROMarr: the *arr companion for games, running as the upstream OCI image so
  # ROM Hub (with pyseccomp sandbox), libarchive-tools, git, igir, rclone and
  # innoextract are all bundled out of the box.
  #
  # PROWLARR_API_KEY, ROMARR_OIDC_CLIENT_SECRET, ROMARR_API_KEY and
  # LIBRARY_API_KEY are loaded from sops via environmentFiles.
  sops.secrets."romarr_env" = {
    sopsFile = ./secrets.yaml;
    key = "romarr_env";
    owner = "root";
    group = "root";
    mode = "0400";
    restartUnits = [ "podman-romarr.service" ];
  };

  # Client API token shared between RomM (stored SHA-256 hashed in
  # public.client_tokens) and ROMarr (via LIBRARY_API_KEY in romarr_env).
  sops.secrets."romm_romarr_token" = {
    sopsFile = ./secrets.yaml;
    key = "romm_romarr_token";
    owner = "postgres";
    group = "postgres";
    mode = "0400";
    restartUnits = [ "romm-provision-tokens.service" ];
  };

  # Declaratively reconcile RomM client API tokens from sops into PostgreSQL.
  # Rotating a token in secrets.yaml updates the row in place.
  systemd.services.romm-provision-tokens = {
    description = "Provision declarative RomM client API tokens";
    wantedBy = [ "multi-user.target" ];
    after = [
      "postgresql.service"
      "romm.service"
    ];
    wants = [ "postgresql.service" ];
    before = [ "podman-romarr.service" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      User = "postgres";
      Group = "postgres";
      ExecStart = pkgs.writeShellScript "romm-provision-tokens" ''
        set -euo pipefail

        provision_token() {
          local name="$1"
          local username="$2"
          local scopes="$3"
          local token_file="$4"

          local raw hash
          raw="$(${pkgs.coreutils}/bin/tr -d '\r\n' < "$token_file")"
          if [ -z "$raw" ]; then
            echo "romm-provision-tokens: empty token for $name" >&2
            exit 1
          fi
          hash="$(printf '%s' "$raw" | ${pkgs.coreutils}/bin/sha256sum | ${pkgs.coreutils}/bin/cut -d' ' -f1)"

          ${config.services.postgresql.package}/bin/psql -v ON_ERROR_STOP=1 -d romm \
            -v t_name="$name" \
            -v t_user="$username" \
            -v t_scopes="$scopes" \
            -v t_hash="$hash" <<'SQL'
        WITH target_user AS (
          SELECT id FROM public.users WHERE username = :'t_user' LIMIT 1
        ),
        updated AS (
          UPDATE public.client_tokens ct
          SET hashed_token = :'t_hash',
              scopes = :'t_scopes',
              expires_at = NULL,
              updated_at = CURRENT_TIMESTAMP
          FROM target_user tu
          WHERE ct.user_id = tu.id
            AND ct.name = :'t_name'
            AND (ct.hashed_token <> :'t_hash' OR ct.scopes <> :'t_scopes' OR ct.expires_at IS NOT NULL)
          RETURNING ct.id
        )
        INSERT INTO public.client_tokens (user_id, name, hashed_token, scopes, expires_at)
        SELECT tu.id, :'t_name', :'t_hash', :'t_scopes', NULL
        FROM target_user tu
        WHERE NOT EXISTS (
          SELECT 1 FROM public.client_tokens ct
          WHERE ct.user_id = tu.id AND ct.name = :'t_name'
        );
        SQL
        }

        provision_token \
          "romarr" \
          "mattia" \
          "roms.read platforms.read collections.read tasks.run" \
          "${config.sops.secrets."romm_romarr_token".path}"
      '';
    };
  };

  virtualisation.oci-containers = {
    backend = "podman";

    containers.romarr = {
      image = "ghcr.io/blizzhacker/romarr:1.31.1";
      ports = [ "6868:6868" ];
      environmentFiles = [ config.sops.secrets."romarr_env".path ];
      environment = {
        # Match the host `romm` user (uid 994, gid 993) so ROMarr can read and
        # write /mnt/roms/library without permission conflicts.
        PUID = "994";
        PGID = "993";
        UMASK = "002";
        TZ = "Europe/Rome";

        ROMARR_HOST = "0.0.0.0";
        ROMARR_PORT = "6868";
        ROMARR_DATA = "/config/romarr.json";
        ROM_HUB_HOME = "/config/rom-hub";
        ROMARR_PUBLIC_URL = "https://romarr.puccia.org";

        # Local RomM library on the shared 100 GB volume. RomM stores every
        # platform directly under /mnt/roms/library/roms/<platform>/.
        LIBRARY_KIND = "romm";
        LIBRARY_PATH = "/mnt/roms/library/roms";
        LIBRARY_URL = "https://romm.puccia.org";

        # Prowlarr and qBittorrent on downloadarr (10.0.46.231).
        # qBittorrent whitelists 10.0.46.0/24 in AuthSubnetWhitelist.
        PROWLARR_URL = "http://10.0.46.231:9696";
        QBITTORRENT_URL = "http://10.0.46.231:8085";
        QBITTORRENT_CATEGORY = "romarr";

        # Compressatorium sidecar on the internal `romarr` podman network.
        COMPRESSATORIUM_URL = "http://compressatorium:8080";

        # Kanidm OIDC (client registered in hosts/kanidm/default.nix).
        ROMARR_OIDC_ENABLED = "true";
        ROMARR_OIDC_ISSUER = "https://id.puccia.org/oauth2/openid/romarr";
        ROMARR_OIDC_CLIENT_ID = "romarr";
        ROMARR_OIDC_DISPLAY_NAME = "Kanidm";
        ROMARR_OIDC_SCOPES = "openid profile email";
      };
      extraOptions = [ "--network=romarr" ];
      volumes = [
        "/var/lib/romarr:/config"
        "/mnt/roms/library:/mnt/roms/library"
        # qBittorrent's `romarr` category dir bind-mounted from the node at the
        # exact path qBittorrent reports, so no Remote Path Mapping is needed.
        "/data/downloads/torrents/romarr:/data/downloads/torrents/romarr:ro"
      ];
    };

    # Compressatorium: multi-tool game image converter (dolphin-tool for RVZ/ISO,
    # chdman, etc.) used by ROMarr for format conversions and decompression.
    # Stays internal on the `romarr` podman network with no host port exposed.
    containers.compressatorium = {
      image = "ghcr.io/pacnpal/compressatorium:4.6.2";
      extraOptions = [ "--network=romarr" ];
      environment = {
        PUID = "994";
        PGID = "993";
        TZ = "Europe/Rome";
        CHD_MODE = "webui";
        COMPRESSATORIUM_MOUNT_ROOT = "/mnt/roms/library";
        CHD_TEMP_DIR = "/mnt/roms/compressatorium-temp";
        MAX_CONCURRENT_JOBS = "1";
        COMPRESSATORIUM_TOOL_NICE = "10";
        COMPRESSATORIUM_TOOL_IOPRIO_CLASS = "2";
        COMPRESSATORIUM_TOOL_IOPRIO_LEVEL = "6";
      };
      volumes = [
        "/var/lib/compressatorium:/config"
        "/mnt/roms/library:/mnt/roms/library"
        # Keep temp conversions on the 100 GB library volume, outside library/,
        # so the 16 GB root disk doesn't fill up and romm-watcher ignores them.
        "/mnt/roms/compressatorium-temp:/mnt/roms/compressatorium-temp"
      ];
    };
  };

  systemd.tmpfiles.rules = [
    "d /var/lib/compressatorium 0750 romm romm -"
    "d /mnt/roms/compressatorium-temp 0750 romm romm -"
  ];

  # Internal bridge network so romarr resolves http://compressatorium:8080 by
  # container name without opening another port on the host.
  systemd.services.podman-network-romarr = {
    description = "Create internal podman network for ROMarr and Compressatorium";
    wantedBy = [ "multi-user.target" ];
    after = [ "network-online.target" ];
    wants = [ "network-online.target" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = pkgs.writeShellScript "podman-network-romarr" ''
        ${pkgs.podman}/bin/podman network exists romarr || \
          ${pkgs.podman}/bin/podman network create romarr
      '';
    };
  };

  systemd.services.podman-compressatorium = {
    wants = [
      "network-online.target"
      "podman-network-romarr.service"
    ];
    after = lib.mkAfter [
      "network-online.target"
      "podman-network-romarr.service"
    ];
    unitConfig.RequiresMountsFor = [
      "/mnt/roms"
      "/var/lib/romm/library"
    ];
  };

  systemd.services.podman-romarr = {
    wants = [
      "network-online.target"
      "romm-provision-tokens.service"
      "podman-network-romarr.service"
      "podman-compressatorium.service"
    ];
    after = lib.mkAfter [
      "network-online.target"
      "romm.service"
      "romm-provision-tokens.service"
      "podman-network-romarr.service"
      "podman-compressatorium.service"
    ];
    unitConfig.RequiresMountsFor = [
      "/mnt/roms"
      "/var/lib/romm/library"
      "/data/downloads/torrents/romarr"
    ];
  };

  # --- offsite backup (Backblaze B2 + restic) ------------------------------
  # Backs up the PostgreSQL dump, user saves/states (assets), scraped
  # covers/metadata (resources), and ROMarr config/state. The 100 GB ROM
  # library is intentionally excluded.
  sops.secrets."b2_key_id".sopsFile = ./secrets.yaml;
  sops.secrets."b2_app_key".sopsFile = ./secrets.yaml;
  sops.secrets."restic_password".sopsFile = ./secrets.yaml;

  sops.templates."romm-restic.env" = {
    content = ''
      AWS_ACCESS_KEY_ID=${config.sops.placeholder."b2_key_id"}
      AWS_SECRET_ACCESS_KEY=${config.sops.placeholder."b2_app_key"}
    '';
    mode = "0400";
  };

  services.restic.backups.romm = {
    initialize = true;
    repository = "s3:s3.eu-central-003.backblazeb2.com/puccia-romm";
    passwordFile = config.sops.secrets."restic_password".path;
    environmentFile = config.sops.templates."romm-restic.env".path;
    backupPrepareCommand = ''
      install -d -m 0700 /var/backup/romm
      ${pkgs.util-linux}/bin/runuser -u postgres -- \
        ${config.services.postgresql.package}/bin/pg_dump -Fc --no-owner romm \
        > /var/backup/romm/romm.dump
      if [ -f /var/lib/romarr/backlog.db ]; then
        ${pkgs.sqlite}/bin/sqlite3 /var/lib/romarr/backlog.db \
          ".backup '/var/backup/romm/romarr-backlog.db'"
      fi
    '';
    paths = [
      "/var/backup/romm/romm.dump"
      "/var/backup/romm/romarr-backlog.db"
      "/var/lib/romm/assets"
      "/var/lib/romm/resources"
      "/var/lib/romarr"
    ];
    exclude = [
      "/var/lib/romarr/backlog.db"
      "/var/lib/romarr/backlog.db-wal"
      "/var/lib/romarr/backlog.db-shm"
    ];
    pruneOpts = [
      "--keep-daily 7"
      "--keep-weekly 4"
      "--keep-monthly 6"
    ];
    timerConfig = {
      OnCalendar = "03:30";
      Persistent = true;
    };
  };

  systemd.services.restic-backups-romm.onFailure = [ "backup-notify-failure@%n.service" ];

  # 80: RomM nginx (for Caddy only); 6868: ROMarr (for Caddy only).
  networking.firewall.allowedTCPPorts = [
    80
    6868
  ];
}
