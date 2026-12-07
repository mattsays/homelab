# cross-seed, with its settings built from what the lab actually has.
#
# The one thing this adds over services.cross-seed is where the settings come
# from: the indexers are read from Prowlarr at start-up instead of being listed
# in Nix. Their ids are Prowlarr's, they change when an indexer is recreated,
# and a Torznab URL built on a stale number is a feed that silently 404s.
#
# The keys never reach the store either: they are read from the sops secrets at
# the same moment, and the file that carries them lives under /run.
{ config, lib, pkgs, ... }:
let
  cfg = config.services.crossseed;
in
{
  options.services.crossseed = {
    enable = lib.mkEnableOption "cross-seed";

    user = lib.mkOption {
      type = lib.types.str;
      default = "cross-seed";
    };

    group = lib.mkOption {
      type = lib.types.str;
      default = "media";
    };

    dataDir = lib.mkOption {
      type = lib.types.path;
      description = "Where the torrent data is, as the *arr see it.";
    };

    linkDir = lib.mkOption {
      type = lib.types.path;
      description = "Where the hardlinks are created. Same filesystem as dataDir.";
    };

    port = lib.mkOption {
      type = lib.types.port;
      default = 2468;
    };

    prowlarr = lib.mkOption {
      type = lib.types.submodule {
        options = {
          url = lib.mkOption { type = lib.types.str; };
          apiKeyFile = lib.mkOption { type = lib.types.path; };
        };
      };
    };

    sonarr = lib.mkOption {
      type = lib.types.submodule {
        options = {
          url = lib.mkOption { type = lib.types.str; };
          apiKeyFile = lib.mkOption { type = lib.types.path; };
        };
      };
    };

    radarr = lib.mkOption {
      type = lib.types.submodule {
        options = {
          url = lib.mkOption { type = lib.types.str; };
          apiKeyFile = lib.mkOption { type = lib.types.path; };
        };
      };
    };

    apiKeyFile = lib.mkOption {
      type = lib.types.path;
      description = "The key cross-seed's own API is protected with.";
    };
  };

  config = lib.mkIf cfg.enable {
    services.cross-seed = {
      enable = true;
      inherit (cfg) user group;

      settings = {
        inherit (cfg) linkDir;
        dataDirs = [ cfg.dataDir ];
        outputDir = "/var/lib/cross-seed/output";
        inherit (cfg) port;
        torrentClients = [ "qbittorrent:http://10.0.46.231:8085" ];
      };

      settingsFile = "/run/crossseed/settings.json";
    };

    systemd.services.crossseed-settings = {
      description = "cross-seed settings, with the indexers Prowlarr really has";
      wantedBy = [ "multi-user.target" ];
      after = [ "network-online.target" ];
      wants = [ "network-online.target" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
      };
      script = ''
        exec ${pkgs.python3}/bin/python3 ${./settings.py} \
          --out /run/crossseed/settings.json \
          --prowlarr-url ${cfg.prowlarr.url} \
          --prowlarr-key-file ${cfg.prowlarr.apiKeyFile} \
          --sonarr-url ${cfg.sonarr.url} \
          --sonarr-key-file ${cfg.sonarr.apiKeyFile} \
          --radarr-url ${cfg.radarr.url} \
          --radarr-key-file ${cfg.radarr.apiKeyFile} \
          --api-key-file ${cfg.apiKeyFile}
      '';
    };

    # The file has to exist before the daemon starts and before systemd tries
    # to load it as a credential.
    systemd.services.cross-seed.after = [ "crossseed-settings.service" ];
    systemd.services.cross-seed.wants = [ "crossseed-settings.service" ];

    users.users.${cfg.user}.extraGroups = [ cfg.group ];
  };
}
