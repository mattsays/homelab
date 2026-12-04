# WireGuard hub: the lab's own VPN, independent of Tailscale.
#
# CT 120 did this in an unprivileged Debian container running the kernel
# module — nothing exotic, and an unprivileged LXC can create a `wireguard`
# interface as long as the module is loaded on the node. This host does the
# same, with the interface declared instead of hand-written.
#
# The private key and the three preshared keys came across unchanged, so every
# peer keeps its configuration: only the address it reaches changes.
#
# The WebUI that used to sit on wg.puccia.org is gone with the container. Peers
# change rarely (the last edit was in April), and adding one is now an entry in
# this file plus the peer's preshared key in secrets.yaml — reproducible, and
# reviewed like everything else.
{ config, ... }:
let
  psk = octet: config.sops.secrets."psk_${octet}".path;
in
{
  networking.wireguard.interfaces.wg0 = {
    ips = [ "10.0.0.1/24" ];
    listenPort = 51820;
    mtu = 1420;
    privateKeyFile = config.sops.secrets."wg_private_key".path;

    # No endpoints on purpose: every peer dials the hub, so its address is
    # learned from the handshake and nothing here goes stale. A peer that is
    # also reachable on a fixed address can declare `endpoint` and skip the
    # wait for its first packet.
    peers = [
      {
        # phone / laptop
        publicKey = "QGfWZNEIkGqZn6psMu1r+j6/yZrHJIAs/27ZCvAsmnk=";
        allowedIPs = [ "10.0.0.2/32" ];
        presharedKeyFile = psk "2";
      }
      {
        # laptop
        publicKey = "zpasqt0psq1ujjiGd+cdmvlJAthXZp5x33RbNzWpySE=";
        allowedIPs = [ "10.0.0.3/32" ];
        presharedKeyFile = psk "3";
      }
      {
        # laptop
        publicKey = "MI52rwJ59jeKQYVYQ06UyVFHr5mItsxzpz2d/K2tFBY=";
        allowedIPs = [ "10.0.0.4/32" ];
        presharedKeyFile = psk "4";
      }
      {
        publicKey = "XC7KrmphRIcuhOFURDgRChrSPFeXxYSWFDy5pKgp4UI=";
        allowedIPs = [ "10.0.0.5/32" ];
      }
      {
        publicKey = "b0IrVAFLYHOcbutxnAk7W7Dcdvqe7E6vgX0cUl9XqBs=";
        allowedIPs = [ "10.0.0.6/32" ];
      }
      {
        # the proxy: it reaches PBS through this tunnel
        publicKey = "ISC2CBcKIo/14FS7Nmu5O1G6969ApQC/6EIvPT1FYCM=";
        allowedIPs = [ "10.0.0.7/32" ];
      }
      {
        # PBS, which answers on its own public address
        publicKey = "cNK2u8v2rsAma4feVpPiu+36kHRp6JLeVBdWO1cyi00=";
        allowedIPs = [ "10.0.0.8/32" ];
      }
      {
        publicKey = "h3Fr8L/llgI3RFKxtz5O0W0MW7SbkrLeoPHPUmtP/Q0=";
        allowedIPs = [ "10.0.0.9/32" ];
      }
    ];
  };

  # The peers reach the lab through the hub, and MASQUERADE is what makes the
  # return path work: without it a peer's packets arrive with a 10.0.0.x
  # source the lab cannot answer.
  networking.nat = {
    enable = true;
    internalInterfaces = [ "wg0" ];
    externalInterface = "eth0";
  };

  networking.firewall.allowedUDPPorts = [ 51820 ];

  sops.secrets."wg_private_key" = {
    sopsFile = ./secrets.yaml;
    key = "wg_private_key";
  };

  sops.secrets."psk_2" = {
    sopsFile = ./secrets.yaml;
    key = "psk_2";
  };

  sops.secrets."psk_3" = {
    sopsFile = ./secrets.yaml;
    key = "psk_3";
  };

  sops.secrets."psk_4" = {
    sopsFile = ./secrets.yaml;
    key = "psk_4";
  };
}
