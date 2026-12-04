# Internal DNS for the lab: dnsmasq, records generated from topology and routes.
{ lib, ... }:
let
  topology = import (../.. + "/topology.nix");
  routes = import (../../lib/routes.nix) { inherit lib topology; };

  # Names that belong to the fleet and are derived from it.
  managed = {
    "dns.puccia.org" = topology.hosts.dns.ip;
  };

  # Not derivable from anything: the Proxmox node, a legacy container, and two
  # peers on another network. This is the part that shrinks as services migrate.
  infrastructure = {
    "host.puccia.org" = "10.0.46.1";
    "media.puccia.org" = "10.0.46.105";
    "oracle.puccia.org" = "10.0.0.8";
    "rustico.puccia.org" = "10.0.0.5";
  };

  # Names that must not exist in the internal zone because they mean something
  # outside: ddns.puccia.org is the public Cloudflare record that points home.
  notInternal = [ "ddns.puccia.org" ];

  # A host whose domain is served by caddy becomes a CNAME; the others need an A.
  hostRecords = lib.mapAttrs' (name: host: lib.nameValuePair host.domain host.ip) (
    lib.filterAttrs (
      _name: host: !(routes ? ${host.domain}) && !(builtins.elem host.domain notInternal)
    ) topology.hosts
  );

  aRecords = infrastructure // managed // hostRecords;

  toAddress = name: ip: "/${name}/${ip}";
  toCname = name: _: "${name},net.puccia.org";
in
{
  # resolved stays enabled and points at dnsmasq (base.nix sets DNS to this
  # host). glibc alone does not follow the CNAME answers, resolved does.
  services.dnsmasq = {
    enable = true;
    # resolved still owns /etc/resolv.conf; dnsmasq adds itself to it, so this
    # container resolves through its own instance instead of over the network.
    resolveLocalQueries = true;

    settings = {
      # Upstream for everything outside puccia.org.
      server = [
        "1.1.1.1"
        "9.9.9.9"
      ];

      # Authoritative for the internal zone: an unknown name is NXDOMAIN, it is
      # never leaked to the public resolvers.
      local = [ "/puccia.org/" ];

      address = lib.mapAttrsToList toAddress aRecords;
      cname = lib.mapAttrsToList toCname routes;

      # net.puccia.org as a host record rather than an address= entry: dnsmasq
      # only follows a CNAME into the target's A record when the target is a
      # host, and glibc clients (the Proxmox node, Debian VMs) do not chase a
      # bare CNAME on their own. Without this they fail to resolve every
      # service name while systemd-resolved clients succeed.
      host-record = [ "net.puccia.org,${topology.hosts.caddy.ip}" ];

      domain-needed = true;
      bogus-priv = true;

      # systemd-resolved keeps TCP 53 on 127.0.0.53/.54 and, unlike 26.05,
      # will not share it with a wildcard bind. Listen only on the address the
      # clients use.
      listen-address = [ "10.0.46.204" ];
      bind-interfaces = true;
    };
  };

  networking.firewall = {
    allowedTCPPorts = [ 53 ];
    allowedUDPPorts = [ 53 ];
  };
}
