# The qui account and the qBittorrent instances, declared.
#
# qui keeps both in its database — there is no config.toml key for either — but
# it exposes them through its REST API, so this module walks that API once per
# boot: the local account first, then the instances, matched by name.
#
#   services.qui.instances.<name>  — a qBittorrent instance, POST or PUT
#   services.qui.provision         — the single local account
#
# A secret is config.sops.placeholder.<name>: the manifest is a sops template,
# so it is a value by the time this runs and never reaches the store.
{ config, lib, pkgs, ... }:
let
  qui = config.services.qui;

  instanceType = lib.types.submodule {
    options = {
      host = lib.mkOption {
        type = lib.types.str;
        example = "http://10.99.0.2:8081";
        description = "qBittorrent base URL, as this host reaches it.";
      };
      username = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
      };
      password = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "config.sops.placeholder.<name>. Cannot be read back from the API.";
      };
      apiKey = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
      };
      basicUsername = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
      };
      basicPassword = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
      };
      tlsSkipVerify = lib.mkOption {
        type = lib.types.bool;
        default = false;
      };
      hasLocalFilesystemAccess = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "qui can read this instance's download paths locally (hardlink detection).";
      };
      useHardlinks = lib.mkOption {
        type = lib.types.bool;
        default = false;
      };
    };
  };

  declares = qui.instances != { } || qui.arr != { };

  manifest = builtins.toJSON {
    url = qui.provision.url;
    # Nulls are dropped: the API rejects a null where it expects a string, and
    # an absent key is what "leave it alone" means.
    source =
      if qui.provision.discoverFrom == null then
        null
      else
        {
          inherit (qui.provision.discoverFrom) url apiKey;
        };
    instances = lib.mapAttrsToList (
      name: item: { inherit name; } // lib.filterAttrs (_: value: value != null) item
    ) qui.instances;

    # The API speaks snake_case for this collection.
    arr = lib.mapAttrsToList (name: item: {
      inherit name;
      inherit (item) type enabled priority;
      base_url = item.baseUrl;
      api_key = item.apiKey;
      timeout_seconds = item.timeoutSeconds;
    }) qui.arr;
  };
in
{
  options.services.qui.instances = lib.mkOption {
    type = lib.types.attrsOf instanceType;
    default = { };
    description = "qBittorrent instances applied at boot, keyed by the name qui shows.";
  };

  options.services.qui.arr = lib.mkOption {
    type = lib.types.attrsOf (
      lib.types.submodule {
        options = {
          type = lib.mkOption {
            type = lib.types.enum [
              "sonarr"
              "radarr"
            ];
          };
          baseUrl = lib.mkOption {
            type = lib.types.str;
            example = "http://10.0.46.232:8989";
          };
          apiKey = lib.mkOption {
            type = lib.types.str;
            description = "config.sops.placeholder.<name>: the same key the *arr pins for themselves.";
          };
          enabled = lib.mkOption {
            type = lib.types.bool;
            default = true;
          };
          priority = lib.mkOption {
            type = lib.types.int;
            default = 0;
          };
          timeoutSeconds = lib.mkOption {
            type = lib.types.int;
            default = 15;
          };
        };
      }
    );
    default = { };
    description = ''
      Sonarr and Radarr, so qui can search them by external id when it looks for
      a cross-seed match. Applied at boot, keyed by the name the interface shows.
    '';
  };

  options.services.qui.provision = {
    # Where qui answers. nixarr runs it as its own unit, with the port taken
    # from nixarr.qbittorrent.webuiPort, so it cannot be read from
    # services.qui.settings.
    # Prowlarr, whose indexers qui should mirror. Discovery reads them from its
    # API; the key is the one Prowlarr itself uses.
    discoverFrom = lib.mkOption {
      type = lib.types.nullOr (
        lib.types.submodule {
          options = {
            url = lib.mkOption { type = lib.types.str; };
            apiKey = lib.mkOption { type = lib.types.str; };
          };
        }
      );
      default = null;
      description = "Discover the Torznab indexers from a Prowlarr and create them here.";
    };
    url = lib.mkOption {
      type = lib.types.str;
      default = "http://127.0.0.1:7476";
      description = "Base URL of the running qui, as this host reaches it.";
    };
    user = lib.mkOption {
      type = lib.types.str;
      default = "admin";
      description = "The single local account. Created only if no user exists yet.";
    };
    apiKeyFile = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = null;
      description = ''
        A qui API key, created once in the interface, for the case where the
        local account cannot exist: with OIDC enabled qui disables the local
        setup, so a script has no session to open. With a key, instances and
        *arr are provisioned with X-API-Key and no login at all.
      '';
    };
    passwordFile = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = null;
      description = ''
        File holding its password. It is also the credential this module uses to
        reach the API, so it has to be the account that exists.
      '';
    };
  };

  config = lib.mkIf declares {
    assertions = [
      {
        assertion = qui.provision.passwordFile != null || qui.provision.apiKeyFile != null;
        message = "services.qui.instances needs provision.passwordFile (no OIDC) or provision.apiKeyFile (OIDC).";
      }
    ];

    sops.templates."qui-instances.json".content = manifest;

    systemd.services.qui-provision = {
      description = "qui: the local account and the instances";
      wantedBy = [ "multi-user.target" ];
      wants = [ "network-online.target" ];
      requires = [ "qui.service" ];
      after = [
        "qui.service"
        "network-online.target"
      ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        # With OIDC on there is no local account to log in with: without an API
        # key the unit skips instead of failing, and the host still deploys.
        ExecCondition =
          if qui.provision.apiKeyFile != null then
            "${pkgs.coreutils}/bin/test -s ${qui.provision.apiKeyFile}"
          else if qui.settings.oidcEnabled or false then
            "${pkgs.coreutils}/bin/false"
          else
            "${pkgs.coreutils}/bin/true";
      };
      script = ''
        # The activation restarts qui and qBittorrent just before this runs, and
        # the API answers 400 for a few seconds while it initialises: one failed
        # call used to fail the whole activation (and the deploy), even though a
        # second later everything worked. Retry here instead.
        for attempt in 1 2 3 4 5; do
          ${pkgs.python3}/bin/python3 ${./apply.py} \
            --manifest ${config.sops.templates."qui-instances.json".path} \
            ${lib.optionalString (qui.provision.apiKeyFile != null)
              "--api-key-file ${toString qui.provision.apiKeyFile}"} \
            --user ${qui.provision.user} \
            ${lib.optionalString (qui.provision.passwordFile != null)
              "--password-file ${toString qui.provision.passwordFile}"} && exit 0
          echo "qui-provision: attempt $attempt failed, retrying in 5s" >&2
          sleep 5
        done
        exit 1
      '';
    };
  };
}
