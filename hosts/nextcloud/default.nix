# Nextcloud: the file cloud, natively on NixOS.
#
# Replaces CT 124, which ran Nextcloud All-in-One: a master container that
# pulled and managed Apache, PHP, PostgreSQL, Redis, imaginary and the push
# daemon as Docker containers. Here the same pieces are systemd units from the
# release: nginx, php-fpm, PostgreSQL, Redis and notify_push.
#
# The user data is a Proxmox volume (topology.nix), copied from CT 124 at the
# cutover: the layout the database stores (one directory per user id,
# appdata_*) is kept as it is, and the old container stays untouched for the
# rollback.
#
# Identity is Kanidm over OIDC (user_oidc). The old instance used LLDAP, whose
# internal ids were UUIDs and named the data directories; the ids are renamed
# to the Kanidm account names, so a login adopts the old account
# (docs/nextcloud.md).
{
  config,
  lib,
  pkgs,
  ...
}:
let
  # Attached by Proxmox at the path the old instance used.
  dataVolume = "/mnt/ncdata";
in
{
  services.nextcloud = {
    enable = true;

    # Nextcloud moves one major at a time: the migration from 32 went 33,
    # 34, 35, one deploy each. A future bump is the same, alone in its deploy
    # (docs/nextcloud.md).
    package = pkgs.nextcloud35;

    hostName = "cloud.puccia.org";
    # TLS ends at Caddy; nginx listens on 80 and is told the request is https.
    https = true;

    # The old AIO allowed 16 GB uploads (post_max_size and
    # upload_max_filesize); the same limit here.
    maxUploadSize = "16G";
    fastcgiTimeout = 3600;

    # config.php and the store apps stay on the root filesystem, where the PBS
    # snapshot covers them. The data folder is the volume, set below: the
    # module's default would be ${datadir}/data, but the old instance used
    # /mnt/ncdata and the database refers to that exact path in oc_storages.
    datadir = "/var/lib/nextcloud";

    config = {
      dbtype = "pgsql";
      dbname = "nextcloud";
      dbuser = "nextcloud";
      # No dbtableprefix: the old database uses Nextcloud's default oc_, and
      # the option is deprecated for anything but a custom prefix.
    };
    database.createLocally = true;

    caching = {
      apcu = true;
      redis = true;
    };
    configureRedis = true;

    # The only preview generator the old instance had beyond PHP's own
    # providers. The module wires the service and the provider list.
    imaginary.enable = true;

    # The apps the old instance had from the app store, plus the OIDC login
    # backend. The ids are the ones the database already knows; the versions
    # come with the release.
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
    # command tests the public name through the proxy, so it can only pass
    # once Caddy points here: it is turned on at the cutover, not before
    # (docs/nextcloud.md).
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

      # The volume, exactly where the old instance had it: the local storage
      # ids in the database (local::/mnt/ncdata/) are paths, and moving them
      # would orphan appdata and anything outside a user's home.
      datadirectory = dataVolume;

      # Kanidm returns preferred_username as "mattia@id.puccia.org"; the
      # account id is the bare name, which is what the old accounts were
      # renamed to. The app applies this to the mapped uid before using it.
      user_oidc.user_id_regexp = "/^([^@]+)@/";

      # Carried from the old config.php: the same behaviour as the AIO
      # instance, not the module's defaults.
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

    # Values from the old config.php that the database depends on: stored
    # credentials (the LDAP bind password among them) are encrypted with
    # 'secret', and local password hashes are salted with 'passwordsalt'.
    # They are read from sops at start, never written to the store.
    secrets = {
      secret = config.sops.secrets."nextcloud_secret".path;
      instanceid = config.sops.secrets."nextcloud_instanceid".path;
      passwordsalt = config.sops.secrets."nextcloud_passwordsalt".path;
    };
  };

  # PostgreSQL is local. 17 is the version the AIO database ran (17.9), so the
  # old dump restores into it directly; a later upgrade is its own step.
  services.postgresql.package = pkgs.postgresql_17;

  # Proxmox mounts the volume root-owned. The first boot installs a fresh
  # instance into it, so it has to belong to the service before that runs;
  # only the directory itself is touched, never its contents.
  # The marker Nextcloud checks before it starts (the old volume already has
  # one; this is for the first boot, before the data is copied).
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
  # Kanidm is the only login. The provider lives in the database (appconfig,
  # like the old LDAP settings did), and NixOS has no option for an app's
  # database settings: nextcloud-setup already runs as the service user with
  # config.php's credentials, so its postStart upserts the provider after
  # every upgrade, and a rebuilt container comes back the same.
  #
  # The uid is the Kanidm account name: Kanidm appends @<domain> to the
  # preferred_username claim, so the regexp in settings below strips it, and a
  # login adopts the old account once its id has been renamed to match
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
  # The three legacy config values, the OIDC client secret, and the Backblaze
  # credentials of the existing restic repository (the bucket the AIO backup
  # wrote to).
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
  # The same repository, bucket and password the old backup used, so the
  # snapshots continue in one history. The database is dumped first: the
  # volume alone is not a consistent copy of a running instance.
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

  # nginx, for Caddy only.
  networking.firewall.allowedTCPPorts = [ 80 ];
}
