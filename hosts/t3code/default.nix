# T3 Code: the always-on control plane for coding agents. The server, its
# sessions, the provider CLIs and the project checkouts live in this container,
# on a 50 GB volume of its own, so long tasks keep running when the laptop is
# off. The Mac only pairs with it (or reaches it through T3 Connect).
{
  config,
  lib,
  pkgs,
  ...
}:
let
  # The Mac runs Antigravity 1.5.27, which has the `usage` command and the
  # file-backed token storage T3 expects; the pinned nixpkgs carries 1.5.13.
  antigravity-cli = pkgs.antigravity-cli.overrideAttrs (old: {
    version = "1.5.27";
    src = pkgs.fetchurl {
      url = "https://storage.googleapis.com/antigravity-public/antigravity-cli/1.5.27-6126849739325440/linux-x64/cli_linux_x64.tar.gz";
      hash = "sha256-cmW5sc5o/OTlsp4SvPuyxnoExnXVsfdpjtbWk+k0ItI=";
    };
  });

  t3code = pkgs.callPackage ../../pkgs/t3code { inherit antigravity-cli; };

  # Everything T3 writes lives on the 50 GB local-lvm volume from topology.nix:
  # user home (provider configuration), T3 home (sessions, SQLite, worktrees),
  # and the projects directory. The container root only carries NixOS.
  volumeDir = "/mnt/t3code";
  t3Home = "${volumeDir}/home";
  t3Data = "${t3Home}/.t3";

  # T3 hashes the Antigravity instance id ("antigravity") into its provider
  # profile directory. The OAuth token file is read by the agy CLI from here.
  antigravityProfile = "${t3Data}/userdata/providers/antigravity/ac0a3dfd6dddb20962cecff6ee5fe65e19d3923be20e52c5ab52ff877f7e4c32";

  initialSettings = pkgs.writeText "t3code-settings.json" ''
    {
      "environmentName": "Homelab",
      "linkedEnvironmentsEnabled": true,
      "defaultModelSelection": {
        "instanceId": "opencode",
        "model": "opencode-go/deepseek-v4.1-flash",
        "options": [
          {
            "id": "variant",
            "value": "max"
          }
        ]
      },
      "textGenerationModelSelection": {
        "instanceId": "opencode",
        "model": "opencode-go/deepseek-v4.1-flash"
      },
      "providerInstances": {
        "opencode": {
          "driver": "opencode",
          "enabled": true,
          "usageAccess": "allowed",
          "config": {
            "binaryPath": "/run/current-system/sw/bin/opencode"
          }
        },
        "antigravity": {
          "driver": "antigravity",
          "enabled": true,
          "usageAccess": "allowed",
          "config": {
            "binaryPath": "/run/current-system/sw/bin/agy",
            "authMethod": "oauth-personal"
          }
        },
        "claudeAgent": {
          "driver": "claudeAgent",
          "enabled": false
        },
        "codex": {
          "driver": "codex",
          "enabled": false
        }
      }
    }
  '';
in
{
  # The Antigravity CLI is unfree in nixpkgs. The rest of the fleet does not
  # need an unfree predicate, so it is scoped to this host.
  nixpkgs.config.allowUnfreePredicate = pkg: lib.getName pkg == "antigravity-cli";

  environment.systemPackages = with pkgs; [
    t3code
    opencode
    antigravity-cli
    git
    gh
    jq
    ripgrep
  ];

  users.groups.t3 = { };
  users.users.t3 = {
    isNormalUser = true;
    description = "T3 Code server";
    group = "t3";
    home = t3Home;
    createHome = true;
  };

  # The Proxmox mount point arrives root-owned and empty. Keep the tree the
  # service writes to owned by t3, also after the volume is recreated.
  systemd.tmpfiles.rules = [
    "d ${volumeDir} 0755 root root -"
    "d ${t3Home} 0750 t3 t3 -"
    "d ${volumeDir}/projects 0750 t3 t3 -"
  ];

  # Provider credentials copied from the Mac. They are encrypted for this
  # VMID's key, so the container decrypts them at activation.
  sops.secrets."opencode_auth" = {
    sopsFile = ./secrets.yaml;
    key = "opencode_auth";
    owner = "t3";
    group = "t3";
    mode = "0400";
  };

  sops.secrets."antigravity_oauth_token" = {
    sopsFile = ./secrets.yaml;
    key = "antigravity_oauth_token";
    owner = "t3";
    group = "t3";
    mode = "0400";
  };

  # Restore the provider credentials and the initial settings on a fresh
  # volume. On an existing home the files are left alone: T3 may have rotated
  # tokens or the user may have changed settings in the UI.
  systemd.services.t3code-seed = {
    description = "Seed T3 Code credentials and settings";
    wantedBy = [ "multi-user.target" ];
    before = [ "t3code.service" ];
    after = [ "mnt-t3code.mount" ];
    requires = [ "mnt-t3code.mount" ];
    path = with pkgs; [
      coreutils
      gnugrep
      jq
      opencode
    ];
    environment = {
      HOME = t3Home;
      T3CODE_HOME = t3Data;
    };
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      User = "t3";
      Group = "t3";
      # The tmpfiles rule creates this on boot, but the first deploy can run
      # tmpfiles before the t3 group exists; the + prefix runs this one as root.
      ExecStartPre = "+${pkgs.coreutils}/bin/install -d -o t3 -g t3 -m 0750 ${volumeDir}/projects";
      ExecStart = pkgs.writeShellScript "t3code-seed" ''
        set -eu
        umask 077

        mkdir -p \
          "${t3Data}/userdata" \
          "${antigravityProfile}/antigravity-acp"
        chmod 700 "${t3Data}" "${antigravityProfile}" "${antigravityProfile}/antigravity-acp"

        settings="${t3Data}/userdata/settings.json"
        if [ ! -e "$settings" ]; then
          install -m 600 ${initialSettings} "$settings"
        fi

        profileSettings="${antigravityProfile}/antigravity-acp/settings.json"
        if [ ! -e "$profileSettings" ]; then
          printf '%s\n' '{"auth":{"type":"oauth-personal"}}' > "$profileSettings"
          chmod 600 "$profileSettings"
        fi

        token="${antigravityProfile}/antigravity-acp/antigravity-oauth-token"
        if [ ! -s "$token" ] && [ -r ${config.sops.secrets."antigravity_oauth_token".path} ]; then
          install -m 600 ${config.sops.secrets."antigravity_oauth_token".path} "$token"
        fi

        # OpenCode keeps its credentials in its database. Import only when no
        # credential is present, so a later refresh on the server is not
        # overwritten with the Mac's older export on every boot.
        if [ -r ${config.sops.secrets."opencode_auth".path} ]; then
          if ! opencode auth list --standalone 2>/dev/null | grep -q 'stored'; then
            opencode auth import ${config.sops.secrets."opencode_auth".path} --standalone
          fi
        fi
      '';
    };
  };

  systemd.services.t3code = {
    description = "T3 Code server";
    wantedBy = [ "multi-user.target" ];
    wants = [
      "t3code-seed.service"
      "network-online.target"
    ];
    after = [
      "t3code-seed.service"
      "network-online.target"
      "mnt-t3code.mount"
    ];
    requires = [ "mnt-t3code.mount" ];
    environment = {
      HOME = t3Home;
      T3CODE_HOME = t3Data;
      XDG_RUNTIME_DIR = "/run/t3code";
      # T3's LAN mode: listen on private LAN/tailnet addresses only, not on
      # loopback only, and announce the LAN address so clients can learn a
      # direct route and prefer it over T3 Connect at home. It is still
      # pairing-gated and is not reachable from the public internet.
      T3CODE_LAN = "true";
      T3CODE_PORT = "3773";
      # First provider probe on a small container can take longer than the
      # default timeout.
      T3CODE_OPENCODE_PROBE_TIMEOUT_MS = "60000";
      T3CODE_ANTIGRAVITY_PROBE_TIMEOUT_MS = "60000";
    };
    serviceConfig = {
      Type = "simple";
      User = "t3";
      Group = "t3";
      RuntimeDirectory = "t3code";
      RuntimeDirectoryMode = "0700";
      WorkingDirectory = t3Home;
      ExecStart = "${t3code}/bin/t3 serve --lan --port 3773 --no-browser";
      Restart = "always";
      RestartSec = 5;
      KillMode = "mixed";
      TimeoutStopSec = 90;
      # Prefer the server over the agent processes when memory is tight.
      OOMScoreAdjust = 100;
    };
  };

  networking.firewall.allowedTCPPorts = [ 3773 ];
}
