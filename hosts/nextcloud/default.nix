# Nextcloud: the file cloud, natively on NixOS.
#
# The pieces are systemd units from the release: nginx, php-fpm, PostgreSQL,
# Redis and notify_push.
#
# The user data is a Proxmox volume (topology.nix): the layout the database
# stores (one directory per user id, appdata_*) is kept as it is.
#
# Identity is Kanidm over OIDC (user_oidc), with the account name as the uid
# (docs/nextcloud.md).
{
  config,
  lib,
  pkgs,
  ...
}:
let
  # Attached by Proxmox; the database refers to this exact path.
  dataVolume = "/mnt/ncdata";
in
{
  services.nextcloud = {
    enable = true;

    # Nextcloud moves one major at a time: one deploy per major, never two
    # (docs/nextcloud.md).
    package = pkgs.nextcloud35;

    hostName = "cloud.puccia.org";
    # TLS ends at Caddy; nginx listens on 80 and is told the request is https.
    https = true;

    # 16 GB uploads (post_max_size and upload_max_filesize).
    maxUploadSize = "16G";
    fastcgiTimeout = 3600;

    # config.php and the store apps stay on the root filesystem, where the PBS
    # snapshot covers them. The data folder is the volume, set below: the
    # module's default would be ${datadir}/data, but the database refers to
    # /mnt/ncdata in oc_storages.
    datadir = "/var/lib/nextcloud";

    config = {
      dbtype = "pgsql";
      dbname = "nextcloud";
      dbuser = "nextcloud";
      # No dbtableprefix: Nextcloud's default oc_ is what the database uses,
      # and the option is deprecated for anything but a custom prefix.
    };
    database.createLocally = true;

    caching = {
      apcu = true;
      redis = true;
    };
    configureRedis = true;

    # Imaginary is the preview generator beyond PHP's own providers. The
    # module wires the service and the provider list.
    imaginary.enable = true;

    # The apps plus the OIDC login backend. The ids are the ones the database
    # knows; the versions come with the release.
    extraApps = {
      inherit (pkgs.nextcloud35Packages.apps)
        calendar
        contacts
        deck
        notes
        tasks
        user_oidc
        ;
    };
    extraAppsEnable = true;
    appstoreEnable = false;

    # The push daemon: the app and the nginx /push/ location. Its setup
    # command tests the public name through the proxy, so it needs Caddy to
    # point here (docs/nextcloud.md).
    notify_push = {
      enable = true;
      package = pkgs.nextcloud-notify_push;
    };

    settings = {
      trusted_domains = [
        "localhost"
        "cloud.puccia.org"
      ];
      # Caddy is the only client; without this every request looks like it
      # came from the proxy. The host's own address is the second hop: the
      # push daemon (unix socket) forwards the request and adds itself to
      # X-Forwarded-For, so Nextcloud must trust it to see the real client.
      trusted_proxies = [
        "10.0.46.201"
        "10.0.46.222"
      ];
      overwritehost = "cloud.puccia.org";
      overwriteprotocol = "https";
      overwrite.cli.url = "https://cloud.puccia.org/";

      # The volume: the local storage ids in the database
      # (local::/mnt/ncdata/) are paths, and moving them would orphan appdata
      # and anything outside a user's home.
      datadirectory = dataVolume;

      # Kanidm returns preferred_username as "mattia@id.puccia.org"; the
      # account id is the bare name. The app applies this to the mapped uid
      # before using it.
      user_oidc.user_id_regexp = "/^([^@]+)@/";

      # Values the database and the clients depend on: not the module's
      # defaults.
      maintenance_window_start = 1;
      loglevel = 2;
      log_type = "syslog";
      preview_max_x = 2048;
      preview_max_y = 2048;
      jpeg_quality = 60;
      trashbin_retention_obligation = "auto, 30";
      versions_retention_obligation = "auto, 30";
      activity_expire_days = 30;
      share_folder = "/Shared";
      allow_local_remote_servers = true;
      davstorage.request_timeout = 3600;
      default_phone_region = "IT";
    };

    # Values the database depends on: stored credentials are encrypted with
    # 'secret', and local password hashes are salted with 'passwordsalt'.
    # They are read from sops at start, never written to the store.
    secrets = {
      secret = config.sops.secrets."nextcloud_secret".path;
      instanceid = config.sops.secrets."nextcloud_instanceid".path;
      passwordsalt = config.sops.secrets."nextcloud_passwordsalt".path;
    };
  };

  # PostgreSQL is local, pinned to 17: the database was created by 17, so a
  # major upgrade is its own step.
  services.postgresql.package = pkgs.postgresql_17;

  # Proxmox mounts the volume root-owned, so the directory has to belong to
  # the service before Nextcloud starts; only the directory itself is touched,
  # never its contents. .ncdata is the marker Nextcloud checks before starting.
  systemd.tmpfiles.rules = [
    "d ${dataVolume} 0750 nextcloud nextcloud -"
    "f ${dataVolume}/.ncdata 0640 nextcloud nextcloud - # Nextcloud data directory"
  ];

  # Nothing that touches the data may start before Proxmox has mounted the
  # volume at /mnt/ncdata.
  systemd.services."nextcloud-setup".unitConfig.RequiresMountsFor = [ dataVolume ];
  systemd.services."nextcloud-cron".unitConfig.RequiresMountsFor = [ dataVolume ];
  systemd.services."phpfpm-nextcloud".unitConfig.RequiresMountsFor = [ dataVolume ];
  # Only when the push daemon is enabled: a bare unit definition would make
  # systemd see a unit with no [Service] section.
  systemd.services."nextcloud-notify_push" = lib.mkIf config.services.nextcloud.notify_push.enable {
    unitConfig.RequiresMountsFor = [ dataVolume ];
  };

  # --- identity --------------------------------------------------------
  # Kanidm is the only login. The provider lives in the database (appconfig),
  # and NixOS has no option for an app's database settings: nextcloud-setup
  # already runs as the service user with config.php's credentials, so its
  # postStart upserts the provider after every upgrade, and a rebuilt
  # container comes back the same.
  #
  # The uid is the Kanidm account name: Kanidm appends @<domain> to the
  # preferred_username claim, so the regexp in settings below strips it
  # (docs/nextcloud.md).
  systemd.services.nextcloud-setup.postStart = ''
    ${lib.getExe config.services.nextcloud.occ} app:disable user_ldap || true
    ${lib.getExe config.services.nextcloud.occ} user_oidc:provider kanidm \
      --clientid nextcloud \
      --clientsecret-file ${config.sops.secrets."nextcloud_oidc_secret".path} \
      --discoveryuri https://id.puccia.org/oauth2/openid/nextcloud/.well-known/openid-configuration \
      --mapping-uid preferred_username \
      --unique-uid 0 \
      --mapping-display-name name \
      --mapping-email email \
      --scope "openid profile email"
  '';

  # --- secrets ---------------------------------------------------------
  # The three config values the database depends on, the OIDC client secret,
  # and the Backblaze credentials of the restic repository.
  sops.secrets = {
    nextcloud_secret.sopsFile = ./secrets.yaml;
    nextcloud_instanceid.sopsFile = ./secrets.yaml;
    nextcloud_passwordsalt.sopsFile = ./secrets.yaml;
    b2_key_id.sopsFile = ./secrets.yaml;
    b2_app_key.sopsFile = ./secrets.yaml;
    restic_password.sopsFile = ./secrets.yaml;

    # Read by the occ call of nextcloud-oidc, which runs as nextcloud; the
    # same value is in hosts/kanidm/secrets.yaml for the OAuth2 client.
    nextcloud_oidc_secret = {
      sopsFile = ./secrets.yaml;
      owner = "nextcloud";
      mode = "0400";
    };
  };

  # --- offsite backup --------------------------------------------------
  # The restic repository, its bucket and its password. The database is
  # dumped first: the volume alone is not a consistent copy of a running
  # instance.
  sops.templates."nextcloud-restic.env" = {
    content = ''
      AWS_ACCESS_KEY_ID=${config.sops.placeholder."b2_key_id"}
      AWS_SECRET_ACCESS_KEY=${config.sops.placeholder."b2_app_key"}
    '';
    mode = "0400";
  };

  services.restic.backups.nextcloud = {
    initialize = true;
    repository = "s3:s3.eu-central-003.backblazeb2.com/puccia-nextcloud";
    passwordFile = config.sops.secrets."restic_password".path;
    environmentFile = config.sops.templates."nextcloud-restic.env".path;

    backupPrepareCommand = ''
      install -d -m 0700 /var/backup/nextcloud
      ${pkgs.util-linux}/bin/runuser -u postgres -- \
        ${config.services.postgresql.package}/bin/pg_dump -Fc nextcloud \
        > /var/backup/nextcloud/nextcloud.dump
    '';

    paths = [
      dataVolume
      "/var/backup/nextcloud"
    ];

    # The volume's ext4 lost+found is owned by an unmapped id and is not
    # readable even by root in the container; restic would fail on it nightly.
    exclude = [ "${dataVolume}/lost+found" ];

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

  systemd.services.restic-backups-nextcloud.onFailure = [
    "backup-notify-failure@%n.service"
  ];

  # nginx, for Caddy only.
  networking.firewall.allowedTCPPorts = [ 80 ];
}
