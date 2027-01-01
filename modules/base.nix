# Configuration shared by every NixOS container.
{ config, lib, pkgs, modulesPath, ... }:
{
  # The Proxmox LXC profile is opt-in in nixpkgs: it is not in module-list.
  imports = [ (modulesPath + "/virtualisation/proxmox-lxc.nix") ];

  # Proxmox owns the network, the hostname and /etc/resolv.conf; NixOS picks
  # them up through systemd-networkd instead of fighting over them.
  proxmoxLXC = {
    enable = true;
    manageNetwork = false;
    manageHostName = false;
  };

  system.stateVersion = "26.05";

  # Colmena needs root over SSH; there is no password on these containers.
  services.openssh = {
    enable = true;
    settings = {
      PermitRootLogin = "yes";
      PasswordAuthentication = false;
    };
  };
  users.users.root.openssh.authorizedKeys.keys = [
    "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAACAQC/uyp36101BIQ/v/SRFLmMeba1fd54KqNC7SiGqJTq04v5XWeOmhTJ5rkLdqbrinbObiaAaeXQoc5n8s0IeSnem018hT/rVyibU6HzzD50hthCbsUM2UrFxd4oG69pzR/oYANY/y4WrfK2Zsri2/KYjSEl6ydXBkFoe/kmhCxFG0eI/Jvgpt9RuFzUj2s0bmCNW9FVJrwgGhgU0HgbfgbiqoNey1YTzCcIWTXowWc4mB5kyOC01fooTe68wE/B82vMR8meUZ17pnK684GzcWvZztmbqIDO/SiXXgLUL7fBKCX632tGEnqCLc5/eKwZ/gFRDLHgnYQiKME/bNYtQm0SMUUy6jdnNE4MwqT/T0ifOHAs7jn1bXZn7tO+vClk/PT5fY5ww9K6qbiUgIH1GZqJkXvB1Nw6sCNJ9tM2eCWI1SetoQihvzuMunaKMRyB27amjvvje5yx6tgW0T+iHS/QbRNVYsOUYyQX/zBx8iROqepa1nnvBJ3ObMHV03VepcT++KVCGReJrMxmRjX3g9NFSlI8K5pe0b57qgld9a5RNmAFey5A/lQsE+xv/oO3R4tPQL3yTc64uG1dtmiYucmQxd6TMxu9o9UCXjcjrbsKIuIatxvcnn0K78+Fp9kwI/3c4WkoN6P+v0xtvjPN0+eeuLa/CfSKuZenp2M9LQreQw== Puccia default keys"
  ];

  networking.firewall.enable = true;

  # Proxmox writes /etc/resolv.conf, but NixOS replaces it with the resolved
  # stub. Without an explicit upstream configured in resolved, the containers
  # fall back to the public resolvers and *.puccia.org does not exist inside
  # the lab. networking.nameservers is not enough when networkd owns the link.
  services.resolved.settings.Resolve = {
    DNS = [ "10.0.46.204" ];
    FallbackDNS = [ ];
  };

  time.timeZone = "Europe/Rome";
  i18n.defaultLocale = "en_US.UTF-8";

  nix.settings = {
    experimental-features = [
      "nix-command"
      "flakes"
    ];
    # The containers are disposable: keep the store small.
    auto-optimise-store = true;
    # Pull x86_64-linux closures straight from the builder over the Proxmox LAN
    # instead of round-tripping them through the workstation.
    substituters = lib.mkIf (!config.services.harmonia.cache.enable) [
      "http://10.0.46.225:5000?priority=30"
    ];
    trusted-public-keys = [
      "cache.puccia.org-1:Xp5kH77CwQdhmvPfNrw1qE9jGuyPg6HmF4u4G6/A+eI="
    ];
    connect-timeout = 3;
    # Trigger automatic GC before small 8 GB container disks fill up during deploys.
    min-free = lib.mkDefault (512 * 1024 * 1024);
    max-free = lib.mkDefault (2 * 1024 * 1024 * 1024);
  };

  # Cap journald disk usage on small container root filesystems.
  services.journald.settings.Journal.SystemMaxUse = "100M";

  # Every deploy adds a generation and Colmena does not clean up. In a 4-6 GB
  # container two closures are already most of the disk, so the GC is not
  # optional. Rollback still exists: pct snapshot + the previous generation
  # until it ages out.
  nix.gc = {
    automatic = true;
    dates = "weekly";
    options = "--delete-older-than 7d";
  };

  # Agent for the beszel hub, on every container. It connects outbound with a
  # universal token, so no port is opened here. The unit is skipped until the
  # token file exists, so a host without the secret is not a failing service.
  # The universal token, decrypted by the host itself: one file, readable by
  # every container plus the deployer.
  sops.secrets."beszel_token" = {
    sopsFile = ../secrets/beszel-token.yaml;
    owner = "beszel-agent";
    group = "beszel-agent";
    mode = "0400";
  };

  # The hub's public key: the token says who may register, the key says who
  # they are talking to.
  sops.secrets."beszel_key" = {
    sopsFile = ../secrets/beszel-token.yaml;
    owner = "beszel-agent";
    group = "beszel-agent";
    mode = "0400";
  };

  # The module sets DynamicUser, which replaces the static beszel-agent user
  # and makes the secret unreadable for the service. The static user is what
  # the secrets are owned by.
  systemd.services.beszel-agent.serviceConfig.DynamicUser = lib.mkForce false;

  services.beszel.agent = {
    enable = true;
    environment = {
      HUB_URL = "http://10.0.46.203:8090";
      # 0.21 knows how to read the token from a file, so it never lands in the
      # world-readable environment.
      TOKEN_FILE = config.sops.secrets."beszel_token".path;
      # KEY wants the key inline; KEY_FILE takes the path to it.
      KEY_FILE = config.sops.secrets."beszel_key".path;
    };
    openFirewall = false; # outbound websocket only
  };

  # Written by the deploy app with the key of this VMID, so the container can
  # decrypt its own secrets at activation.
  sops.age.keyFile = "/var/lib/sops-nix/age.key";

  systemd.services."backup-notify-failure@" = {
    description = "Send ntfy alert when backup unit %i fails";
    path = [ pkgs.curl ];
    serviceConfig = {
      Type = "oneshot";
      ExecStart = "${pkgs.writeShellScript "backup-notify-failure" ''
        unit="$1"
        host="${config.services.beszel.agent.environment.SYSTEM_NAME or "homelab"}"
        curl -fsS -m 10 \
          -H "Title: Backups" \
          -H "Priority: high" \
          -d "Backup failed on $host ($unit)" \
          https://ntfy.puccia.org/backups || true
      ''} %i";
    };
  };

  environment.systemPackages = with pkgs; [
    curl
    htop
  ];
}
