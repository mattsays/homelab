# The Prowlarr indexers and applications, declared.
#
# Nix can declare the service; it cannot declare the content of its database.
# This closes that gap the only way Prowlarr allows — its own API, at boot:
#
#   services.prowlarr.indexers     — what the add-indexer dialog writes
#   services.prowlarr.applications — Sonarr, Radarr and the rest, with the keys
#
# A field that carries a secret points at a sops secret by its placeholder:
#
#   apiKey = config.sops.placeholder.sonarr_apikey;
#
# The manifest is a sops template, so the token is replaced during activation and
# the key never exists in the Nix store.
{ config, lib, pkgs, ... }:
let
  prowlarr = config.services.prowlarr;

  resourceType = lib.types.submodule {
    options = {
      implementation = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        example = "FlareSolverr";
        description = ''
          The schema to start from, for the collections that have one per
          implementation. Indexers normally use sortName instead.
        '';
      };
      sortName = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        example = "itatorrents";
        description = ''
          The definition to start from, as Prowlarr names it internally. This is
          the key that identifies an indexer schema: every Cardigann definition
          shares implementation = "Cardigann", so the implementation alone picks
          an arbitrary one.
        '';
      };
      fields = lib.mkOption {
        type = lib.types.attrsOf lib.types.anything;
        default = { };
        description = ''
          Field values by field name. A secret is
          config.sops.placeholder.<name>, which the sops template below
          replaces at activation.
        '';
      };
      settings = lib.mkOption {
        type = lib.types.attrsOf lib.types.anything;
        default = { };
        example = {
          enable = true;
          priority = 25;
        };
        description = "Everything outside fields: priority, tags, appProfileId, syncLevel.";
      };
    };
  };

  withNames = lib.mapAttrsToList (name: item: item // { inherit name; });

  declares =
    prowlarr.indexers != { }
    || prowlarr.indexersFile != null
    || prowlarr.indexerProxies != { }
    || prowlarr.applications != { }
    || prowlarr.downloadClients != { };
in
{
  options.services.prowlarr.indexers = lib.mkOption {
    type = lib.types.attrsOf resourceType;
    default = { };
    description = "Indexers applied at boot, keyed by the name Prowlarr shows.";
  };

  options.services.prowlarr.indexersFile = lib.mkOption {
    type = lib.types.nullOr lib.types.str;
    default = null;
    description = ''
      A file holding the JSON list of indexers in the same shape as the
      indexers option, read when the service runs. It exists for the data that
      must not be written in Nix: a sops secret path, decrypted at activation.
    '';
  };

  options.services.prowlarr.hostConfig = lib.mkOption {
    type = lib.types.attrsOf lib.types.anything;
    default = { };
    example = {
      authenticationMethod = "forms";
      authenticationRequired = "disabled";
    };
    description = ''
      Settings that Prowlarr keeps in its database rather than in config.xml —
      authentication above all. Merged over whatever the interface holds.
    '';
  };

  options.services.prowlarr.apiKey = lib.mkOption {
    type = lib.types.nullOr lib.types.str;
    default = null;
    description = ''
      The key this instance must use. Left alone Prowlarr generates one on first
      start, and nothing else in the lab can know it: the declarative sync, the
      modules and any script read this file.
    '';
  };

  options.services.prowlarr.configXml = lib.mkOption {
    type = lib.types.path;
    default = "${prowlarr.dataDir}/config.xml";
    defaultText = lib.literalExpression "${config.services.prowlarr.dataDir}/config.xml";
    description = ''
      The config.xml this module reads the API key from. It is not always
      dataDir: nixarr starts Prowlarr with -data= elsewhere and leaves dataDir
      at its default.
    '';
  };

  options.services.prowlarr.indexerProxies = lib.mkOption {
    type = lib.types.attrsOf resourceType;
    default = { };
    example = {
      FlareSolverr = {
        implementation = "FlareSolverr";
        fields = {
          host = "http://localhost:8191/";
          requestTimeout = 60;
        };
      };
    };
    description = "Indexer proxies (FlareSolverr and friends), keyed by the name Prowlarr shows.";
  };

  options.services.prowlarr.downloadClients = lib.mkOption {
    type = lib.types.attrsOf resourceType;
    default = { };
    example = {
      qBittorrent = {
        implementation = "QBittorrent";
        fields = {
          host = "10.99.0.2";
          port = 8081;
          useSsl = false;
          category = "prowlarr";
        };
      };
    };
    description = "Download clients Prowlarr grabs with, keyed by the name it shows.";
  };

  options.services.prowlarr.applications = lib.mkOption {
    type = lib.types.attrsOf resourceType;
    default = { };
    example = {
      Sonarr = {
        implementation = "Sonarr";
        settings = {
          syncLevel = "fullSync";
          enable = true;
        };
        fields = {
          prowlarrUrl = "http://10.0.46.231:9696";
          baseUrl = "http://10.0.46.232:8989";
          apiKey = config.sops.placeholder.sonarr_apikey;
        };
      };
    };
    description = ''
      Applications applied at boot, keyed by the name Prowlarr shows. Their API
      keys are the ones the *arr pin for themselves, through sops.
    '';
  };

  config = lib.mkIf declares {
    assertions = [
      {
        assertion = prowlarr.enable;
        message = "services.prowlarr.indexers/applications is set on a host where Prowlarr is not enabled.";
      }
    ];

    # The manifest holds the secrets, so it is rendered by sops during
    # activation: /run/secrets/rendered/prowlarr.json. Nothing sensitive is
    # ever written to the store.
    sops.templates."prowlarr.json".content = builtins.toJSON {
      url = "http://127.0.0.1:" + toString prowlarr.settings.server.port;
      retries = 60;
      delay = 2;
      indexers = withNames prowlarr.indexers;
      indexerProxies = withNames prowlarr.indexerProxies;
      applications = withNames prowlarr.applications;
      downloadClients = withNames prowlarr.downloadClients;
      hostConfig = prowlarr.hostConfig;
    };

    # The API key this instance must use. Left alone Prowlarr generates one on
    # first start and nothing else can know it; written before every start, a
    # fresh instance already has the one the rest of the lab expects.
    systemd.services.prowlarr.preStart = lib.mkIf (prowlarr.apiKey != null) ''
      cfg=${prowlarr.configXml}
      key=${lib.escapeShellArg prowlarr.apiKey}
      [ -f "$cfg" ] || exit 0
      if ${pkgs.gnugrep}/bin/grep -q '<ApiKey>' "$cfg"; then
        ${pkgs.gnused}/bin/sed -i "s|<ApiKey>[^<]*</ApiKey>|<ApiKey>$key</ApiKey>|" "$cfg"
      else
        ${pkgs.gnused}/bin/sed -i "s|</Config>|<ApiKey>$key</ApiKey></Config>|" "$cfg"
      fi
    '';

    systemd.services.prowlarr-declarative = {
      description = "Declarative Prowlarr indexers and applications";
      wantedBy = [ "multi-user.target" ];
      wants = [ "network-online.target" ];
      # Prowlarr must be running: this is a client of its API.
      requires = [ "prowlarr.service" ];
      after = [
        "prowlarr.service"
        "network-online.target"
      ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
      };
      script =
        let
          indexersArg = lib.optionalString (
            prowlarr.indexersFile != null
          ) "--indexers ${lib.escapeShellArg prowlarr.indexersFile} ";
        in
        ''
          exec ${pkgs.python3}/bin/python3 ${./apply.py} \
            --manifest ${config.sops.templates."prowlarr.json".path} \
            ${indexersArg}--config-xml ${prowlarr.configXml}
        '';
    };
  };
}
