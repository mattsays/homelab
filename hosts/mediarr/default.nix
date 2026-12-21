# The media gateway. The library volume belongs to the host now: it is
# mounted once on the node (/srv/media) and bind-mounted into the media hosts,
# so this one no longer serves NFS to the lab (docs/media.md).
#
# What is left here: the SMB share for the host outside the lab, over the
# tailnet, and tailscaled. The share is read-only and open: the peer on the
# tailnet is trusted, and the bind mount is read-only anyway, so a mistake on
# the far side cannot touch the library.
{ config, lib, pkgs, ... }:
{
  # --- SMB for the outside host ------------------------------------------
  # Guest access (no user, no password) is deliberate. Nothing is exposed
  # outside the tailnet: the interface is the boundary, and the firewall only
  # opens there.
  services.samba = {
    enable = true;
    openFirewall = false;
    settings = {
      global = {
        "server string" = "mediarr";
        "workgroup" = "WORKGROUP";
        "server min protocol" = "SMB2_10";
        "security" = "user";
        # An unknown user becomes the guest instead of a login prompt.
        "map to guest" = "Bad User";
        "guest account" = "nobody";
      };
      media = {
        path = "/data";
        browseable = "yes";
        "read only" = "yes";
        "guest ok" = "yes";
        "public" = "yes";
      };
    };
  };

  # services.tailscale.openFirewall already trusts tailscale0; the ports are
  # declared anyway so the intent is readable without the tailnet module.
  networking.firewall.interfaces."tailscale0" = {
    allowedTCPPorts = [ 139 445 ];
    allowedUDPPorts = [ 137 138 ];
  };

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
  # The node state is in secrets.yaml and is seeded only on a fresh container;
  # after that tailscaled owns the file.
  sops.secrets."tailscale_state".sopsFile = ./secrets.yaml;

  systemd.services.tailscaled-state = {
    description = "seed tailscaled with the saved node state";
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
