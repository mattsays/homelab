# The player. It reads two libraries and writes nothing to either of them: the
# local one arrives as a read-only bind mount from the host, the remote one over
# NFS on the tailnet. Its transcode and prepared-download scratch is a separate
# SSD volume of its own, never a library.
#
# Silo runs natively via services.silo (modules/silo) with local PostgreSQL 18
# (pgvector) and local Redis, replacing the old Podman omnibus container.
{
  config,
  inputs,
  lib,
  pkgs,
  ...
}:
let
  # The stable prefix the player sees its libraries under. The local binds
  # (from Proxmox) and the remote NFS exports are mounted here.
  mediaDir = "/mnt/media";

  # The systemd mount units of the remote NFS libraries over the tailnet. The
  # local movies and tvshows arrive as Proxmox bind mounts before systemd starts.
  mediaMountUnits = [
    "mnt-media-pippo-movies.mount"
    "mnt-media-pippo-shows.mount"
  ];

  # Persistent state (artwork, plugin cache, secret key). Transcoded and
  # prepared-download files live on the separate SSD scratch volume.
  stateDir = "/var/lib/silo";
  scratchDir = "/mnt/scratch";
  transcodeDir = "${scratchDir}/transcode";
  downloadDir = "${scratchDir}/download-artifacts";

  # SECRET_KEY_FILE holds the raw master key (no KEY= prefix). If an old
  # /var/lib/silo/silo.env from the Podman omnibus container is present,
  # silo-secret-key extracts SECRET_KEY from it once; otherwise it generates a
  # new random key. Losing it makes encrypted database fields unreadable, so it
  # belongs in the backup.
  secretKeyFile = "${stateDir}/secret-key";
  legacyEnvFile = "${stateDir}/silo.env";

  # The encrypted sops file for this host.
  secretsFile = ./. + "/secrets.yaml";
  haveSecrets = builtins.pathExists secretsFile;

  # Pinned unstable package set matching the prebuilt x86_64-linux store path
  # from the Silo flake (c6886d43ba48ee635b6fdd0959ce725b4d72efd2).
  siloPkg =
    inputs.nixpkgs-unstable.legacyPackages.${pkgs.stdenv.hostPlatform.system}.callPackage
      ../../pkgs/silo
      { };

  # One deployment document for SILO_CONFIG_FILE: apiVersion 1, official plugin
  # catalog, secrets as fromFile references read directly by the silo user.
  # The OIDC client is Kanidm's: its issuer carries the client name, and the
  # callback is built from SILO_PUBLIC_URL.
  deploymentDocument = pkgs.writeText "silo-deployment.json" (
    builtins.toJSON {
      apiVersion = 1;
      plugins."silo.auth.oidc" = {
        catalog = "silo";
        version = "0.3.0";
        config.display_name.value = "Kanidm";
        config.connection = {
          issuer_url = "https://id.puccia.org/oauth2/openid/silo";
          client_id = "silo";
          client_secret.fromFile = config.sops.secrets.silo_oidc_client_secret.path;
        };
        auth_binding = {
          capability_id = "oidc";
          enabled = true;
          auto_provision = true;
          callback = "stable";
        };
      };

      # Official autoscan plugin. It has no global configuration: the
      # Sonarr/Radarr connection is created as an Autoscan source in Silo.
      plugins."silo.autoscan.arr" = {
        catalog = "silo";
        version = "0.1.4";
      };

      # silo.requests.arr (approved community plugin) is declared below via
      # services.silo.pluginProvisioning, which calls the admin API using the
      # sops-managed silo_admin_token.
    }
  );
in
{
  imports = [ ../../modules/silo ];

  # --- the libraries ------------------------------------------------------
  # movies and tvshows are Proxmox bind mounts of /srv/media (topology.nix),
  # read-only. The remote library below stays a mount unit: a player must boot
  # even when the far side of the tailnet is asleep, and come up with an empty
  # shelf rather than hang.
  fileSystems."${mediaDir}/pippo/movies" = {
    device = "100.102.64.96:/home/admin_0/media-stack/automatic-media/movies";
    fsType = "nfs";
    options = [
      "ro"
      "nofail"
      "soft"
      "timeo=50"
      "retrans=2"
      "_netdev"
      "x-systemd.requires=tailscaled.service"
      "x-systemd.after=tailscaled.service"
    ];
  };

  fileSystems."${mediaDir}/pippo/shows" = {
    device = "100.102.64.96:/home/admin_0/media-stack/automatic-media/tv-shows";
    fsType = "nfs";
    options = [
      "ro"
      "nofail"
      "soft"
      "timeo=50"
      "retrans=2"
      "_netdev"
      "x-systemd.requires=tailscaled.service"
      "x-systemd.after=tailscaled.service"
    ];
  };

  # The remote library arrives over the tailnet. The tailscaled state is stored
  # encrypted in secrets.yaml (key `tailscale_state`) and seeded only on a fresh
  # container by `tailscaled-state`.
  #
  # Proxmox refuses device_passthrough on this privileged container (it needs
  # the privilege to mount NFS). /dev/net/tun is therefore bind-mounted by hand
  # in /etc/pve/lxc/233.conf, together with the device cgroup allow:
  #
  #   lxc.mount.entry: /dev/net/tun dev/net/tun none bind,create=file 0 0
  #   lxc.cgroup2.devices.allow: c 10:200 rwm
  #
  # Those two lines are not in topology.nix; reapply them if CT 233 is
  # recreated.
  services.tailscale = {
    enable = true;
    openFirewall = true;
    # Tailscale split DNS advertises ~puccia.org on tailscale0 (100.100.100.100),
    # which times out from this container and breaks radarr/sonarr/id lookups.
    # Use the lab resolver (10.0.46.204) configured in modules/base.nix instead.
    extraSetFlags = [ "--accept-dns=false" ];
  };

  # The iGPU is not passed through by the provider (it refuses the device on a
  # privileged container), so /dev/dri is bind-mounted by hand in
  # /etc/pve/lxc/233.conf. With that in place Silo uses Quick Sync; the host
  # packages keep the Intel drivers available for hardware transcoding.
  hardware.graphics = {
    enable = true;
    extraPackages = with pkgs; [
      intel-media-driver
      intel-compute-runtime
    ];
  };

  # --- secrets & account --------------------------------------------------
  # Keep GID 1000 so the silo group matches the media export / legacy volume
  # ownership.
  users.groups.silo.gid = 1000;

  sops.secrets = lib.mkIf haveSecrets {
    silo_oidc_client_secret = {
      sopsFile = secretsFile;
      key = "silo_oidc_client_secret";
      owner = "silo";
      group = "silo";
      mode = "0440";
      restartUnits = [ "silo.service" ];
    };

    # Admin API bearer token used by silo-plugin-provision.service to manage
    # community/third-party plugins declaratively (e.g. silo.requests.arr).
    silo_admin_token = {
      sopsFile = secretsFile;
      key = "silo_admin_token";
      owner = "root";
      group = "root";
      mode = "0400";
      restartUnits = [ "silo-plugin-provision.service" ];
    };

    # The node key/state of tailscaled. Seeded only when the container is
    # rebuilt; a running node keeps its own copy under /var/lib/tailscale.
    playarr_tailscale_state = {
      sopsFile = secretsFile;
      key = "tailscale_state";
      owner = "root";
      group = "root";
      mode = "0400";
      restartUnits = [ "tailscaled.service" ];
    };
  };

  warnings = lib.optional (!haveSecrets)
    "hosts/playarr/secrets.yaml is missing: silo.auth.oidc needs the Kanidm client for silo and its client secret in an encrypted file (key silo_oidc_client_secret). No placeholder is created here.";

  # --- the player ---------------------------------------------------------
  services.silo = {
    enable = true;
    package = siloPkg;
    mode = "integrated";

    inherit stateDir transcodeDir;
    downloadArtifactDir = downloadDir;
    mediaDirs = [ mediaDir ];

    # 8080 web/API, 8096 Jellyfin compat, 13378 Audiobookshelf compat, 8094/udp direct.
    port = 8080;
    jellyfinPort = 8096;
    audiobookshelfPort = 13378;
    directUdpPort = 8094;
    openFirewall = true;

    inherit secretKeyFile;
    configFile = lib.mkIf haveSecrets deploymentDocument;

    database.createLocally = true; # PostgreSQL 18 + pgvector
    redis.createLocally = true;
    meilisearch.createLocally = false;

    hardwareAcceleration = {
      enable = true;
      type = "qsv";
      device = "/dev/dri/renderD128";
    };

    settings = {
      publicUrl = "https://player.puccia.org";
      localUrl = "http://10.0.46.233:8080";
      # Caddy is the only reverse proxy in front of this host.
      trustedProxies = [ "10.0.46.201/32" ];

      jellyfinEnabled = true;
      jellyfinServerName = "Silo";
      audiobookshelfEnabled = true;
      playback.transcodeEnabled = true;

      # Settings carried over from the live database (server_settings).
      scanner.workers = 8;
      matcher.workers = 8;
      database.maxConnections = 20;
      database.userDbPoolMaxOpen = 500;
      recommendations = {
        provider = "custom-9dc168";
        model = "text-embedding-3-small";
      };
      backup.enabled = false;
    };

    # Declarative provisioning for approved community / third-party plugins via
    # Silo's admin API (SILO_CONFIG_FILE only accepts official catalog plugins).
    pluginProvisioning = lib.mkIf haveSecrets {
      enable = true;
      adminTokenFile = config.sops.secrets.silo_admin_token.path;
      includeApprovedCommunityPlugins = true;
      repositories = [
        {
          url = "https://raw.githubusercontent.com/Silo-Community/silo-plugins/main/manifest.json";
          displayName = "Approved community";
          enabled = true;
        }
      ];
      plugins."silo.requests.arr" = {
        repository = "https://raw.githubusercontent.com/Silo-Community/silo-plugins/main/manifest.json";
        version = "0.1.15";
        enabled = true;
        updatePolicy = "auto";
      };
    };
  };

  # Ensure mount points and scratch/device permissions exist.
  systemd.tmpfiles.rules = [
    "d ${stateDir} 0750 silo silo -"
    "d /mnt/media 0755 root root -"
    "d /mnt/media/pippo 0755 root root -"
    "d /mnt/media/pippo/movies 0755 root root -"
    "d /mnt/media/pippo/shows 0755 root root -"
    "d ${transcodeDir} 0750 silo silo -"
    "d ${downloadDir} 0750 silo silo -"
    # The render nodes are bind-mounted from the host with their 0660 mode;
    # the container's render group GID may differ from the Proxmox host's.
    "z /dev/dri/card1 0666 root root -"
    "z /dev/dri/renderD128 0666 root root -"
  ];

  # Seed tailscaled with the saved node state on a fresh container.
  systemd.services.tailscaled-state = {
    description = "seed tailscaled with the saved node state";
    wantedBy = [ "multi-user.target" ];
    before = [ "tailscaled.service" ];
    unitConfig.ConditionPathExists = "!/var/lib/tailscale/tailscaled.state";
    path = [ pkgs.coreutils ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
    };
    script = ''
      install -d -m 0700 /var/lib/tailscale
      install -m 0600 ${config.sops.secrets.playarr_tailscale_state.path} /var/lib/tailscale/tailscaled.state
    '';
  };

  # Ensure SECRET_KEY_FILE exists once. If upgrading from the legacy Podman
  # container, extract SECRET_KEY from /var/lib/silo/silo.env so existing
  # encrypted database fields remain readable.
  systemd.services.silo-secret-key = {
    description = "Silo: create or migrate the SECRET_KEY_FILE on first boot";
    wantedBy = [ "multi-user.target" ];
    before = [ "silo.service" ];
    after = [ "systemd-tmpfiles-setup.service" ];
    path = [
      pkgs.coreutils
      pkgs.gnugrep
      pkgs.gnused
    ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
    };
    script = ''
      umask 077
      install -d -m 0750 -o silo -g silo ${stateDir}
      if [ ! -s ${secretKeyFile} ]; then
        if [ -s ${legacyEnvFile} ] && grep -q '^SECRET_KEY=' ${legacyEnvFile}; then
          grep '^SECRET_KEY=' ${legacyEnvFile} | head -n1 | sed 's/^SECRET_KEY=//' > ${secretKeyFile}
        else
          head -c 48 /dev/urandom | base64 | tr -d '\n' > ${secretKeyFile}
          printf '\n' >> ${secretKeyFile}
        fi
      fi
      chown silo:silo ${secretKeyFile}
      chmod 0400 ${secretKeyFile}
    '';
  };

  # Wait for the secret key and attempt the remote NFS mounts before starting
  # Silo. Wants (not Requires) for NFS so a sleeping remote peer leaves an empty
  # shelf instead of stopping the player. RequiresMountsFor makes the scratch
  # SSD volume a hard dependency.
  systemd.services.silo = {
    requires = [ "silo-secret-key.service" ];
    after = [ "silo-secret-key.service" ] ++ mediaMountUnits;
    wants = mediaMountUnits;
    unitConfig.RequiresMountsFor = [ scratchDir ];
  };
}
