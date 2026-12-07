
# Silo, as a NixOS service.
#
# The module owns the API server and its declarative plugin document. It does
# not create PostgreSQL or Redis: those are ordinary NixOS services and belong
# to the host that already declares them. It also does not set up the iGPU
# drivers, because that is a property of the machine, not of Silo.
#
# The package is pkgs/silo, built from the pinned upstream revision. The
# deployment document is the one from
# https://siloserver.org/docs/provision-plugins: one JSON file, passed through
# SILO_CONFIG_FILE, with secrets as fromFile references to systemd credentials
# rather than values in the store.
{ config, lib, pkgs, ... }:
let
  inherit (lib)
    mkEnableOption
    mkIf
    mkOption
    optional
    optionalAttrs
    types
    ;

  cfg = config.services.silo;

  oidcPlugin = optionalAttrs cfg.oidc.enable {
    "silo.auth.oidc" = {
      catalog = cfg.oidc.catalog;
    } // optionalAttrs (cfg.oidc.version != null) {
      version = cfg.oidc.version;
    } // {
      config = {
        display_name.value = cfg.oidc.displayName;
        connection = {
          issuer_url = cfg.oidc.issuerUrl;
          client_id = cfg.oidc.clientId;
          client_secret.fromFile = "/run/credentials/silo.service/${cfg.oidc.clientSecretCredential}";
        };
      } // optionalAttrs (cfg.oidc.allowedGroups != null || cfg.oidc.adminGroups != null) {
        access = lib.filterAttrs (_: value: value != null) {
          allowed_groups = cfg.oidc.allowedGroups;
          admin_groups = cfg.oidc.adminGroups;
        };
      };
      auth_binding = {
        capability_id = cfg.oidc.capabilityId;
        enabled = true;
        auto_provision = cfg.oidc.autoProvision;
        callback = cfg.oidc.callback;
      };
    };
  };

  plugins = cfg.plugins // oidcPlugin;
  hasProvisioning = plugins != { } || cfg.aiProviders != { };

  deploymentDocument = pkgs.writeText "silo-deployment.json" (builtins.toJSON (
    { apiVersion = 1; }
    // optionalAttrs (plugins != { }) { plugins = plugins; }
    // optionalAttrs (cfg.aiProviders != { }) { ai_providers = cfg.aiProviders; }
  ));

  firewallTcp =
    optional cfg.openFirewall cfg.ports.web
    ++ optional (cfg.openFirewall && cfg.jellyfin.enable) cfg.ports.jellyfin
    ++ optional cfg.openFirewall cfg.ports.audiobookshelf;
  firewallUdp = optional cfg.openFirewall cfg.ports.directUdp;
in
{
  options.services.silo = {
    enable = mkEnableOption "Silo, the media streaming server";

    package = mkOption {
      type = types.package;
      default = pkgs.callPackage ../../pkgs/silo { };
      defaultText = lib.literalExpression "pkgs.callPackage ../../pkgs/silo { }";
      description = "The Silo server package.";
    };

    user = mkOption {
      type = types.str;
      default = "silo";
      description = "Service account. It also owns the database role of the same name.";
    };

    group = mkOption {
      type = types.str;
      default = "silo";
      description = "Service group.";
    };

    uid = mkOption {
      type = types.int;
      default = 1000;
      description = "uid of the service account; 1000 matches the media export's owner.";
    };

    gid = mkOption {
      type = types.int;
      default = 1000;
      description = "gid of the service group; 1000 matches the media export's group.";
    };

    dataDir = mkOption {
      type = types.str;
      default = "/var/lib/silo";
      description = ''
        Root of Silo's state. The upstream defaults for artwork, plugins and
        the Jellyfin Web install live under /var/lib/silo, so changing this
        only moves the directories this module sets explicitly; leave it at
        the default unless the Jellyfin Web path is changed in the admin UI as
        well.
      '';
    };

    mediaDir = mkOption {
      type = types.str;
      default = "/mnt/media";
      example = "/mnt/media";
      description = ''
        Path where the host mounts the libraries, and the value exported as
        MEDIA_CONTAINER_ROOT. Silo itself stores one absolute folder path per
        library in its database: this option does not rewrite those paths, it
        fixes the prefix the host mounts them under. The upstream MEDIA_ROOT is
        the Compose host-side path and has no native equivalent; here the
        library is already at this path. Keep the value stable after libraries
        exist.
      '';
    };

    publicUrl = mkOption {
      type = types.nullOr types.str;
      default = null;
      example = "https://player.example.org";
      description = "Value of SILO_PUBLIC_URL. Required for OIDC: the callback is built from it.";
    };

    localUrl = mkOption {
      type = types.nullOr types.str;
      default = null;
      description = "Value of SILO_LOCAL_URL.";
    };

    trustedProxies = mkOption {
      type = types.listOf types.str;
      default = [ ];
      example = [ "10.0.0.1/32" ];
      description = "CIDRs of reverse proxies, rendered as SILO_TRUSTED_PROXIES.";
    };

    databaseUrl = mkOption {
      type = types.str;
      default = "postgres://silo@/silo?host=/run/postgresql";
      description = ''
        Value of DATABASE_URL. The default uses the PostgreSQL Unix socket and
        peer authentication, so no password is needed. The database role must
        be named like the service user.
      '';
    };

    redisUrl = mkOption {
      type = types.nullOr types.str;
      default = null;
      example = "redis://127.0.0.1:6379";
      description = "Value of REDIS_URL.";
    };

    postgresTune = mkOption {
      type = types.str;
      default = "off";
      description = "Value of POSTGRES_TUNE. Off for an externally managed database.";
    };

    secretKeyFile = mkOption {
      type = types.str;
      default = "/var/lib/silo/secret_key";
      description = ''
        File containing the raw SECRET_KEY, exported as SECRET_KEY_FILE. It
        lives outside the Nix store and must be backed up; losing it makes
        stored credentials unrecoverable. sops-nix can own this file.
      '';
    };

    generateSecretKey = mkOption {
      type = types.bool;
      default = true;
      description = ''
        Generate SECRET_KEY on first boot when secretKeyFile is empty. Set to
        false when sops or another manager owns the file.
      '';
    };

    plugins = mkOption {
      type = types.attrsOf types.attrs;
      default = { };
      example = lib.literalExpression ''
        {
          "silo.tmdb" = {
            catalog = "silo";
            version = "1.2.31";
          };
        }
      '';
      description = ''
        Plugin entries of the deployment document, keyed by plugin id. The
        OIDC entry is generated from services.silo.oidc and wins over a key of
        the same name here.
      '';
    };

    aiProviders = mkOption {
      type = types.attrsOf types.attrs;
      default = { };
      description = ''
        ai_providers section of the deployment document. Keys must be declared
        with fromFile or fromEnv, never inline.
      '';
    };

    oidc = {
      enable = mkEnableOption "the silo.auth.oidc plugin";

      issuerUrl = mkOption {
        type = types.nullOr types.str;
        default = null;
        example = "https://id.example.org/oauth2/openid/silo";
        description = ''
          The provider's discovery issuer, exactly as its discovery document
          reports it. Kanidm issues one issuer per client, so this includes
          the client name.
        '';
      };

      clientId = mkOption {
        type = types.str;
        default = "silo";
        description = "OIDC client id.";
      };

      clientSecretFile = mkOption {
        type = types.str;
        default = "/run/secrets/silo-oidc-client-secret";
        description = ''
          Host path of the OIDC client secret, read by systemd as a
          LoadCredential source. Provision it with sops or the secret manager;
          it is never put in the Nix store.
        '';
      };

      clientSecretCredential = mkOption {
        type = types.str;
        default = "oidc_client_secret";
        description = "systemd credential name; the deployment document refers to it under /run/credentials/silo.service/.";
      };

      displayName = mkOption {
        type = types.str;
        default = "Single sign-on";
        description = "Button label shown on the sign-in page.";
      };

      catalog = mkOption {
        type = types.str;
        default = "silo";
        description = "Plugin catalog.";
      };

      version = mkOption {
        type = types.nullOr types.str;
        default = "0.3.0";
        example = "0.3.0";
        description = ''
          Plugin version to pin. The default is the current silo.auth.oidc
          release in the official catalog; set to null to omit the field and
          follow the installation's update policy.
        '';
      };

      capabilityId = mkOption {
        type = types.str;
        default = "oidc";
        description = "auth_binding.capability_id.";
      };

      callback = mkOption {
        type = types.enum [ "stable" "numbered" ];
        default = "stable";
        description = "auth_binding.callback.";
      };

      autoProvision = mkOption {
        type = types.bool;
        default = true;
        description = "Create local accounts on first sign-in.";
      };

      allowedGroups = mkOption {
        type = types.nullOr types.str;
        default = null;
        description = ''
          Group claim values allowed to sign in. Null means no group rule: any
          account the provider authenticates can sign in. Set this when the
          provider's groups are known.
        '';
      };

      adminGroups = mkOption {
        type = types.nullOr types.str;
        default = null;
        description = "Group claim values that grant administrator access. Null grants none.";
      };
    };

    jellyfin = {
      enable = mkOption {
        type = types.bool;
        default = true;
        description = "Enable the Jellyfin/Emby-compatible API.";
      };

      publicUrl = mkOption {
        type = types.nullOr types.str;
        default = null;
        description = "Address Jellyfin apps should use (SILO_JELLYFIN_PUBLIC_URL).";
      };

      serverName = mkOption {
        type = types.nullOr types.str;
        default = null;
        description = "Name shown to Jellyfin apps (SILO_JELLYFIN_SERVER_NAME).";
      };
    };

    transcode = {
      enable = mkOption {
        type = types.bool;
        default = true;
        description = "Enable video transcoding.";
      };

      hwAccel = mkOption {
        type = types.enum [ "auto" "qsv" "vaapi" "nvenc" "videotoolbox" "none" ];
        default = "auto";
        description = "SILO_HW_ACCEL.";
      };

      hwDevice = mkOption {
        type = types.nullOr types.str;
        default = null;
        example = "/dev/dri/renderD128";
        description = "SILO_HW_DEVICE.";
      };

      dir = mkOption {
        type = types.str;
        default = "/var/lib/silo/transcode";
        description = "SILO_TRANSCODE_DIR.";
      };

      ffmpeg = mkOption {
        type = types.package;
        default = pkgs.jellyfin-ffmpeg;
        description = "FFmpeg package; SILO_FFMPEG_PATH is set to its ffmpeg binary.";
      };
    };

    downloadArtifactDir = mkOption {
      type = types.str;
      default = "/var/lib/silo/download-artifacts";
      description = "SILO_DOWNLOAD_ARTIFACT_DIR: prepared downloads that must survive restarts.";
    };

    extraEnvironment = mkOption {
      type = types.attrsOf types.str;
      default = { };
      description = "Additional environment variables for the Silo process.";
    };

    ports = {
      web = mkOption {
        type = types.port;
        default = 8080;
        description = "Web app and Silo API port (PORT).";
      };
      jellyfin = mkOption {
        type = types.port;
        default = 8096;
        description = "Jellyfin-compatible API port (JF_PORT).";
      };
      audiobookshelf = mkOption {
        type = types.port;
        default = 13378;
        description = "Audiobookshelf-compatible API port (ABS_PORT).";
      };
      directUdp = mkOption {
        type = types.port;
        default = 8094;
        description = "Direct-connection UDP port.";
      };
    };

    openFirewall = mkOption {
      type = types.bool;
      default = true;
      description = "Open the Silo ports in the host firewall.";
    };

    serviceDependencies = mkOption {
      type = types.listOf types.str;
      default = [ ];
      example = [ "postgresql.service" "redis-silo.service" ];
      description = "Extra units Silo requires and starts after.";
    };
  };

  config = mkIf cfg.enable {
    assertions = [
      {
        assertion = !cfg.oidc.enable || cfg.oidc.issuerUrl != null;
        message = "services.silo.oidc.enable needs services.silo.oidc.issuerUrl.";
      }
    ];

    users.groups.${cfg.group}.gid = cfg.gid;

    users.users.${cfg.user} = {
      isSystemUser = true;
      group = cfg.group;
      uid = cfg.uid;
      home = cfg.dataDir;
      extraGroups = [
        "video"
        "render"
      ];
    };

    systemd.tmpfiles.rules = [
      "d ${cfg.dataDir} 0750 ${cfg.user} ${cfg.group} -"
      "d ${cfg.dataDir}/plugins 0750 ${cfg.user} ${cfg.group} -"
      "d ${cfg.dataDir}/artwork 0750 ${cfg.user} ${cfg.group} -"
      "d ${cfg.dataDir}/compat 0750 ${cfg.user} ${cfg.group} -"
      "d ${cfg.dataDir}/userdb 0750 ${cfg.user} ${cfg.group} -"
      "d ${cfg.transcode.dir} 0750 ${cfg.user} ${cfg.group} -"
      "d ${cfg.downloadArtifactDir} 0750 ${cfg.user} ${cfg.group} -"
    ];

    systemd.services.silo-secret-key = mkIf cfg.generateSecretKey {
      description = "Silo: generate SECRET_KEY on first boot";
      wantedBy = [ "multi-user.target" ];
      before = [ "silo.service" ];
      after = [ "systemd-tmpfiles-setup.service" ];
      path = [ pkgs.coreutils ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
      };
      script = ''
        install -d -m 0750 -o ${cfg.user} -g ${cfg.group} ${cfg.dataDir}
        install -d -m 0750 -o ${cfg.user} -g ${cfg.group} "$(dirname ${cfg.secretKeyFile})"
        if [ ! -s ${cfg.secretKeyFile} ]; then
          umask 077
          head -c 48 /dev/urandom | base64 > ${cfg.secretKeyFile}
        fi
        # This unit runs as root; Silo reads the file as ${cfg.user}. Make the
        # ownership and mode explicit so the fallback path is readable by the
        # service, not only by root.
        chown ${cfg.user}:${cfg.group} ${cfg.secretKeyFile}
        chmod 0400 ${cfg.secretKeyFile}
      '';
    };

    systemd.services.silo = {
      description = "Silo media server";
      wantedBy = [ "multi-user.target" ];
      wants = [ "network-online.target" ];
      after = [
        "network-online.target"
      ] ++ optional cfg.generateSecretKey "silo-secret-key.service"
        ++ cfg.serviceDependencies;
      requires = optional cfg.generateSecretKey "silo-secret-key.service"
        ++ cfg.serviceDependencies;

      # Processes the server shells out to. They are not link-time
      # dependencies of the Go binary:
      #   jellyfin-ffmpeg  encoders
      #   nodejs_24        npm and Node for the Jellyfin Web installer
      #   git              that installer clones jellyfin-web
      #   postgresql_18    pg_dump for Silo's own backups
      #   vips             the runtime library's command-line tools
      path = [
        pkgs.jellyfin-ffmpeg
        pkgs.nodejs_24
        pkgs.git
        pkgs.postgresql_18
        pkgs.vips
        pkgs.coreutils
      ];

      environment = {
        DATABASE_URL = cfg.databaseUrl;
        SECRET_KEY_FILE = cfg.secretKeyFile;
        POSTGRES_TUNE = cfg.postgresTune;

        MEDIA_CONTAINER_ROOT = cfg.mediaDir;
        SILO_ARTWORK_PATH = "${cfg.dataDir}/artwork";
        SILO_PLUGIN_CACHE_DIR = "${cfg.dataDir}/plugins";
        SILO_TRANSCODE_DIR = cfg.transcode.dir;
        SILO_DOWNLOAD_ARTIFACT_DIR = cfg.downloadArtifactDir;
        SILO_FFMPEG_PATH = "${cfg.transcode.ffmpeg}/bin/ffmpeg";
        SILO_HW_ACCEL = cfg.transcode.hwAccel;
        SILO_TRANSCODE_ENABLED = lib.boolToString cfg.transcode.enable;

        SILO_JELLYFIN_ENABLED = lib.boolToString cfg.jellyfin.enable;

        PORT = toString cfg.ports.web;
        JF_PORT = toString cfg.ports.jellyfin;
        ABS_PORT = toString cfg.ports.audiobookshelf;
        NODE_OPTIONS = "--use-openssl-ca";
      } // optionalAttrs (cfg.publicUrl != null) {
        SILO_PUBLIC_URL = cfg.publicUrl;
      } // optionalAttrs (cfg.localUrl != null) {
        SILO_LOCAL_URL = cfg.localUrl;
      } // optionalAttrs (cfg.trustedProxies != [ ]) {
        SILO_TRUSTED_PROXIES = lib.concatStringsSep "," cfg.trustedProxies;
      } // optionalAttrs (cfg.redisUrl != null) {
        REDIS_URL = cfg.redisUrl;
      } // optionalAttrs (cfg.transcode.hwDevice != null) {
        SILO_HW_DEVICE = cfg.transcode.hwDevice;
      } // optionalAttrs hasProvisioning {
        SILO_CONFIG_FILE = deploymentDocument;
      } // optionalAttrs (cfg.jellyfin.publicUrl != null) {
        SILO_JELLYFIN_PUBLIC_URL = cfg.jellyfin.publicUrl;
      } // optionalAttrs (cfg.jellyfin.serverName != null) {
        SILO_JELLYFIN_SERVER_NAME = cfg.jellyfin.serverName;
      } // cfg.extraEnvironment;

      serviceConfig = {
        User = cfg.user;
        Group = cfg.group;
        ExecStart = "${cfg.package}/bin/silo";
        Restart = "on-failure";
        RestartSec = "5s";
        # Migrations run before the listener and can take minutes on a large
        # library.
        TimeoutStartSec = "20min";
        LimitNOFILE = 65536;
        NoNewPrivileges = true;
        PrivateTmp = true;
      } // optionalAttrs cfg.oidc.enable {
        LoadCredential = [
          "${cfg.oidc.clientSecretCredential}:${cfg.oidc.clientSecretFile}"
        ];
      };

      unitConfig.RequiresMountsFor = [ cfg.dataDir ];
    };

    environment.systemPackages = [ cfg.package ];

    networking.firewall.allowedTCPPorts = firewallTcp;
    networking.firewall.allowedUDPPorts = firewallUdp;
  };
}