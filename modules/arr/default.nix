# What we declare of an *arr beyond the service itself.
#
# Two things, and they belong together because they are the same story: the
# application's own database is the truth for its root folders, and its
# config.xml is the truth for its API key — neither is a NixOS option, and both
# have to be reached through the API or the file at boot.
#
#   services.sonarr.rootFolders = [ "/data/tvshows" ];
#   services.sonarr.pinApiKey = true;
#
# rootFolders: a path that is missing is created through /api/v3/rootfolder,
# an existing one is only checked, nothing is ever removed.
#
# pinApiKey: the key lives in sops as `<app>_apikey`, the secret is handed to
# the service user, and config.xml is patched before every start — the
# application honours the file, not `SONARR__APIKEY`, and left alone it
# generates a key nobody else can know.
{ config, lib, pkgs, ... }:
let
  apps = [
    "sonarr"
    "radarr"
    "lidarr"
    "readarr"
  ];

  cfg = name: config.services.${name};

  roots = lib.filter (name: (cfg name).rootFolders != [ ]) apps;
  pinned = lib.filter (name: (cfg name).pinApiKey) apps;
  oidcApps = lib.filter (name: (cfg name).oidc != null) apps;
  accountApps = lib.filter (name: (cfg name).localAccount != null) apps;
  notifyApps = lib.filter (name: (cfg name).notifications != [ ]) apps;
  clientApps = lib.filter (name: (cfg name).downloadClient != null) apps;

  apiKeyFile =
    name:
    if builtins.hasAttr "${name}_apikey" config.sops.secrets then
      config.sops.secrets."${name}_apikey".path
    else
      "${(cfg name).dataDir}/config.xml";

  rootUnit = name: {
    description = "${name}: declared root folders";
    wantedBy = [ "multi-user.target" ];
    wants = [ "network-online.target" ];
    requires = [ "${name}.service" ];
    after = [
      "${name}.service"
      "network-online.target"
    ];
    unitConfig.RequiresMountsFor = [ "/data" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
    };
    script = ''
      exec ${pkgs.python3}/bin/python3 ${./apply.py} \
        --app ${name} \
        --url http://127.0.0.1:${toString (cfg name).settings.server.port} \
        --api-key-file ${apiKeyFile name} \
        ${lib.concatMapStringsSep " " (root: "--path ${root}") (cfg name).rootFolders}
    '';
  };

  keyScript = name: ''
    cfg="${(cfg name).dataDir}/config.xml"
    key=$(cat ${config.sops.secrets."${name}_apikey".path})
    if [ -f "$cfg" ]; then
      if ${pkgs.gnugrep}/bin/grep -q '<ApiKey>' "$cfg"; then
        ${pkgs.gnused}/bin/sed -i "s|<ApiKey>[^<]*</ApiKey>|<ApiKey>$key</ApiKey>|" "$cfg"
      else
        ${pkgs.gnused}/bin/sed -i "s|</Config>|<ApiKey>$key</ApiKey></Config>|" "$cfg"
      fi
    else
      ${pkgs.coreutils}/bin/install -d -m 0700 "$(${pkgs.coreutils}/bin/dirname "$cfg")"
      ${pkgs.coreutils}/bin/printf '<?xml version="1.0" encoding="utf-8"?>\n<Config>\n  <ApiKey>%s</ApiKey>\n</Config>\n' "$key" > "$cfg"
    fi
  '';
  # Authentication lives in config.xml as flat elements, and the servarr module
  # can only write INI sections — so these are written before every start, the
  # same way the key is. Left to the API, the method is accepted and never
  # applied: the running instance keeps reporting the previous one.
  oidcScript =
    name:
    let
      o = (cfg name).oidc;
    in
    lib.optionalString (o != null) ''
      cfg="${(cfg name).dataDir}/config.xml"
      if [ -f "$cfg" ]; then
        set_el() {
          el=$1
          val=$(printf '%s' "$2" | ${pkgs.gnused}/bin/sed 's/[&|]/\\&/g')
          if ${pkgs.gnugrep}/bin/grep -q "<$el>" "$cfg"; then
            ${pkgs.gnused}/bin/sed -i "s|<''${el}>[^<]*</''${el}>|<''${el}>$val</''${el}>|" "$cfg"
          else
            ${pkgs.gnused}/bin/sed -i "s|</Config>|  <$el>$val</$el>\n</Config>|" "$cfg"
          fi
        }

        set_el AuthenticationMethod Oidc
        set_el AuthenticationRequired Enabled
        set_el OidcAuthority ${lib.escapeShellArg o.authority}
        set_el OidcClientId ${lib.escapeShellArg o.clientId}
        set_el OidcClientSecret "$(cat ${config.sops.secrets."${name}_oidc_secret".path})"
        set_el OidcScopes ${lib.escapeShellArg o.scopes}
        set_el OidcUserIdentifier ${lib.escapeShellArg o.authorizedUser}
        # The proxy is trusted, so the application believes X-Forwarded-Proto
        # and builds its OIDC URLs over https — which is what Kanidm has
        # registered. Without this it says http and the token exchange fails.
        set_el TrustedNetworks ${lib.escapeShellArg o.trustedNetworks}
      fi
    '';
  accountUnit =
    name:
    let
      a = (cfg name).localAccount;
    in
    {
      description = "the account ${name} authenticates with";
      wantedBy = [ "multi-user.target" ];
      requires = [ "${name}.service" ];
      after = [ "${name}.service" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
      };
      script = ''
        exec ${pkgs.python3}/bin/python3 ${./account.py} \
          --port ${toString (cfg name).settings.server.port} \
          --api-key-file ${apiKeyFile name} \
          --allowed-host ${lib.escapeShellArg a.allowedHost} \
          --user ${lib.escapeShellArg a.username} \
          --password-file ${a.passwordFile}
      '';
    };

  downloadClientUnit =
    name:
    let
      d = (cfg name).downloadClient;
    in
    {
      description = "the download client ${name} sends releases to";
      wantedBy = [ "multi-user.target" ];
      requires = [ "${name}.service" ];
      after = [ "${name}.service" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
      };
      script = ''
        exec ${pkgs.python3}/bin/python3 ${./downloadclient.py} \
          --port ${toString (cfg name).settings.server.port} \
          --api-key-file ${apiKeyFile name} \
          --name ${lib.escapeShellArg d.name} \
          --implementation ${lib.escapeShellArg d.implementation} \
          --host ${lib.escapeShellArg d.host} \
          --client-port ${toString d.port} \
          ${lib.concatStringsSep " " (lib.mapAttrsToList (k: v: "--set " + lib.escapeShellArg (k + "=" + (if builtins.isBool v then (if v then "true" else "false") else toString v))) d.fields)}
      '';
    };

  notifyUnit =
    name:
    let
      unit = name + ".service";
    in
    {
      description = "the webhook notifications of " + name;
      wantedBy = [ "multi-user.target" ];
      requires = [ unit ];
      after = [ unit ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
      };
      script =
        let
          want = (cfg name).notifications;
          one = n: ''
            ${pkgs.python3}/bin/python3 ${./notify.py} \
              --port ${toString (cfg name).settings.server.port} \
              --api-key-file ${apiKeyFile name} \
              --name ${lib.escapeShellArg n.name} \
              --url-file ${n.urlFile} \
              --method ${n.method} \
              ${lib.concatMapStringsSep " " (tr: "--trigger " + tr) n.triggers}
          '';
        in
        lib.concatMapStringsSep "\n" one want;
    };

in
{
  options.services = lib.genAttrs apps (name: {
    rootFolders = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      example = [ "/data/tvshows" ];
      description = ''
        Root folders, by path. A missing one is created at boot; an existing one
        is only checked. Nothing is ever removed.
      '';
    };

    downloadClient = lib.mkOption {
      type = lib.types.nullOr (
        lib.types.submodule {
          options = {
            name = lib.mkOption { type = lib.types.str; };
            implementation = lib.mkOption { type = lib.types.str; };
            host = lib.mkOption { type = lib.types.str; };
            port = lib.mkOption { type = lib.types.port; };
            # Field values by the name the application's schema uses. The
            # category is called tvCategory in Sonarr and movieCategory in
            # Radarr, so it is passed here and not guessed in the module.
            fields = lib.mkOption {
              type = lib.types.attrsOf (lib.types.oneOf [ lib.types.str lib.types.int lib.types.bool ]);
              default = { };
            };
          };
        }
      );
      default = null;
      description = ''
        The client releases are sent to. Without one the application can
        search and decide, and has nowhere to put what it finds.
      '';
    };

    notifications = lib.mkOption {
      type = lib.types.listOf (
        lib.types.submodule {
          options = {
            name = lib.mkOption { type = lib.types.str; };
            # The URL carries a token: it is read from this file at run time.
            urlFile = lib.mkOption { type = lib.types.path; };
            method = lib.mkOption {
              type = lib.types.str;
              default = "POST";
            };
            triggers = lib.mkOption {
              type = lib.types.listOf lib.types.str;
              default = [ ];
            };
          };
        }
      );
      default = [ ];
      description = "Webhook notifications, created through the API.";
    };

    localAccount = lib.mkOption {
      type = lib.types.nullOr (
        lib.types.submodule {
          options = {
            username = lib.mkOption { type = lib.types.str; };
            passwordFile = lib.mkOption { type = lib.types.path; };
            allowedHost = lib.mkOption { type = lib.types.str; };
          };
        }
      );
      default = null;
      description = ''
        The local account, created through the API. It is the way in when the
        identity provider is unreachable; without one, the login form asks for
        credentials that do not exist.
      '';
    };

    oidc = lib.mkOption {
      type = lib.types.nullOr (
        lib.types.submodule {
          options = {
            authority = lib.mkOption { type = lib.types.str; };
            clientId = lib.mkOption { type = lib.types.str; };
            scopes = lib.mkOption {
              type = lib.types.str;
              default = "openid profile email";
            };
            # Not a claim name: the application compares this literal value with
            # the identifiers it reads from the claims (verified email, sub, …)
            # and lets in nobody when they do not match.
            authorizedUser = lib.mkOption {
              type = lib.types.str;
              description = "The identifier that is allowed in, as the provider reports it (an email, a sub).";
            };
            trustedNetworks = lib.mkOption {
              type = lib.types.str;
              default = "";
              description = "Networks whose X-Forwarded-* headers are believed, e.g. 10.0.46.0/24.";
            };
          };
        }
      );
      default = null;
      description = ''
        Sign in through an OIDC provider. The client secret is read from the
        sops secret `<app>_oidc_secret`, and the values are written into
        config.xml before every start.
      '';
    };

    pinApiKey = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Take the API key from the sops secret `<app>_apikey` and write it into
        config.xml before every start, handing the secret to the service user.
      '';
    };
  });

  config = {
    assertions =
      map (name: {
        assertion = (cfg name).enable;
        message = "services.${name}.rootFolders is set on a host where ${name} is not enabled.";
      }) roots
      ++ map (name: {
        assertion = (cfg name).enable;
        message = "services.${name}.pinApiKey is set on a host where ${name} is not enabled.";
      }) pinned;

    systemd.services =
      lib.listToAttrs (map (name: lib.nameValuePair "arr-rootfolder-${name}" (rootUnit name)) roots)
      // lib.listToAttrs (
        map (name: lib.nameValuePair name {
          preStart = (lib.optionalString ((cfg name).pinApiKey) (keyScript name)) + oidcScript name;
        }) (pinned ++ oidcApps)
      )
      // lib.listToAttrs (map (name: lib.nameValuePair "arr-account-${name}" (accountUnit name)) accountApps)
      // lib.listToAttrs (map (name: lib.nameValuePair "arr-downloadclient-${name}" (downloadClientUnit name)) clientApps)
      // lib.listToAttrs (map (name: lib.nameValuePair "arr-notify-${name}" (notifyUnit name)) notifyApps);

    sops.secrets =
      lib.listToAttrs (
        map (name: lib.nameValuePair "${name}_apikey" {
          owner = (cfg name).user;
          mode = "0400";
        }) pinned
      )
      // lib.listToAttrs (
        map (name: lib.nameValuePair "${name}_oidc_secret" {
          owner = (cfg name).user;
          mode = "0400";
        }) oidcApps
      );
  };
}
