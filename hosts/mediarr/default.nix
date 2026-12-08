# The storage appliance. It owns /data and exports it to the three
# consumers; nothing else runs here, and the only thing it serves is NFS, to
# three known addresses.
#
# It is the one privileged container in the fleet: the kernel's nfsd is not
# namespaced, so an unprivileged container cannot be an NFS server. The export
# is read-write for the two hosts that write and read-only for the player, so a
# bug in the player cannot delete the library.
{ config, lib, pkgs, ... }:
{
  services.nfs.server = {
    enable = true;

    # One export, one filesystem. The consumers mount the whole thing so an
    # import stays a hard link: link() runs on this filesystem, and that is
    # what makes a completed download appear in the library instantly instead
    # of being copied.
    exports = ''
      /data 10.0.46.231(rw,no_subtree_check) \
                10.0.46.232(rw,no_subtree_check) \
                10.0.46.233(ro,no_subtree_check)
    '';

    # The volume is a Proxmox mount point: it is there before this unit runs.
    createMountPoints = false;
  };

  # The module does not open the port itself.
  networking.firewall.allowedTCPPorts = [ 2049 ];

  systemd.services.nfs-kernel-server = {
    unitConfig.RequiresMountsFor = [ "/data" ];
  };

  # The service users on the other hosts share this group, and the uid table is
  # static in nixpkgs — sonarr is the same uid on every host — so ownership
  # survives the NFS round trip instead of turning into nobody.
  users.groups.media = {
    gid = 1000;
  };

  # The tree the consumers expect. On the real volume these already exist and
  # tmpfiles only re-asserts the mode; on a fresh one this is what lets the
  # applications create their root folders.
  systemd.tmpfiles.rules = [
    "d /data 0775 root media -"
    "d /data/movies 0775 root media -"
    "d /data/tvshows 0775 root media -"
    "d /data/downloads 0775 root media -"
    "d /data/downloads/torrents 0775 root media -"
  # cross-seed hardlinks the data it matches here: same filesystem, so a link
  # costs nothing and the *arr see a complete file.
  "d /data/downloads/cross-seed 2775 root media -"
    "d /data/downloads/incomplete 0775 root media -"
  ];

  # --- the tailnet --------------------------------------------------------
  # Proxmox refuses device_passthrough on this privileged container, so
  # /dev/net/tun is bind-mounted by hand in /etc/pve/lxc/230.conf:
  #
  #   lxc.mount.entry: /dev/net/tun dev/net/tun none bind,create=file 0 0
  #   lxc.cgroup2.devices.allow: c 10:200 rwm
  #
  # Those two lines are not in topology.nix; reapply them if CT 230 is
  # recreated.
  #
  # The state of CT 105 ("media", 100.80.145.7) is already in secrets.yaml.
  # CT 105 is stopped, so this container can take over that identity without
  # two nodes answering with the same key. The state is seeded only on a fresh
  # container; after that tailscaled owns the file.
  sops.secrets."tailscale_state".sopsFile = ./secrets.yaml;

  systemd.services.tailscaled-state = {
    description = "seed tailscaled with the identity of the media container";
    wantedBy = [ "multi-user.target" ];
    before = [ "tailscaled.service" ];
    # Only on a container that has never run tailscaled.
    unitConfig.ConditionPathExists = "!/var/lib/tailscale/tailscaled.state";
    path = [ pkgs.coreutils ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
    };
    script = ''
      install -d -m 0700 /var/lib/tailscale
      install -m 0600 ${config.sops.secrets."tailscale_state".path} /var/lib/tailscale/tailscaled.state
    '';
  };

  services.tailscale = {
    enable = true;
    openFirewall = true;
  };

}
