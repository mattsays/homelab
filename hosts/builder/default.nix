# Dedicated x86_64-linux remote builder for the Mac (nix-darwin).
#
# The Mac connects via ssh-ng://nix-builder@builder.puccia.org using
# /etc/nix/builder_ed25519. base.nix already enables openssh, flakes,
# auto-optimise-store and weekly GC.
{ lib, pkgs, ... }:
{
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
}
