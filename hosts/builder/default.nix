# Dedicated x86_64-linux remote builder for the Mac (nix-darwin).
#
# The Mac connects via ssh-ng://nix-builder@builder.puccia.org using
# /etc/nix/builder_ed25519. base.nix already enables openssh, flakes,
# auto-optimise-store and weekly GC.
{
  config,
  lib,
  pkgs,
  inputs,
  ...
}:
{
  # builder is the central deploy node for the fleet (Colmena runs here).
  environment.systemPackages = [
    pkgs.git
    pkgs.nixd
    pkgs.nodejs
    pkgs.sops
    inputs.colmena.packages.${pkgs.stdenv.hostPlatform.system}.colmena
  ];

  users.groups.nix-builder = { };
  users.users.nix-builder = {
    isSystemUser = true;
    description = "Remote Nix builder";
    group = "nix-builder";
    shell = pkgs.bash;
    openssh.authorizedKeys.keys = [
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAICJh2jXNOsg8bh32rKzyERv1ol4oYVLKMKN/k0bF67Bf builder@localhost"
    ];
  };

  nix.settings = {
    trusted-users = [
      "root"
      "nix-builder"
    ];
    max-jobs = 4;
    cores = 0;
    system-features = lib.mkForce [
      "benchmark"
      "big-parallel"
      "nixos-test"
    ];
    # Trigger GC automatically when the 50G store fills up during large builds.
    min-free = 5 * 1024 * 1024 * 1024;
    max-free = 15 * 1024 * 1024 * 1024;
  };

  # Serve /nix/store over the Proxmox LAN so containers pull closures directly
  # from the builder (modules/base.nix points at http://10.0.46.225:5000).
  sops.secrets."harmonia_sign_key".sopsFile = ./secrets.yaml;

  services.harmonia.cache = {
    enable = true;
    signKeyPaths = [ config.sops.secrets."harmonia_sign_key".path ];
    settings = {
      bind = "0.0.0.0:5000";
      priority = 30;
    };
  };

  networking.firewall.extraCommands = ''
    iptables -A nixos-fw -s 10.0.46.0/24 -p tcp --dport 5000 -j nixos-fw-accept
  '';
}
