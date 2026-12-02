# Single source of truth for the NixOS fleet.
#
# Everything that has to agree between Proxmox, Caddy, DNS and deploy-rs lives
# here: the VMID, the address, the resources, the public name. Adding a service
# means adding one entry plus its host directory.
{
  # Bootstrap image: built once from nixosConfigurations.base and uploaded to
  # /var/lib/vz/template/cache/ on the node.
  template = "local:vztmpl/nixos-image-lxc-proxmox-26.11.20261201.3fa8acb-x86_64-linux.tar.xz";

  hosts = {
    caddy = {
      vmid = 201;
      ip = "10.0.46.201";
      cores = 1;
      memory = 512;
      diskSize = "8G";
      domain = "net.puccia.org";
      # holds the ACME account and the certificates
      lifecycle = "persistent";
      # Start first: everything else is reached through the proxy.
      startupOrder = 0;
    };

    dns = {
      vmid = 204;
      ip = "10.0.46.204";
      cores = 1;
      memory = 512;
      diskSize = "8G";
      domain = "dns.puccia.org";
      # every record is generated, nothing to keep here
      lifecycle = "ephemeral";
    };

    beszel = {
      vmid = 203;
      ip = "10.0.46.203";
      cores = 1;
      memory = 512;
      diskSize = "8G";
      domain = "beszel.puccia.org";
      # holds the metrics history and the system registry
      lifecycle = "persistent";
    };

    ddns = {
      vmid = 202;
      ip = "10.0.46.202";
      cores = 1;
      memory = 512;
      diskSize = "8G";
      domain = "ddns.puccia.org";
      lifecycle = "ephemeral";
    };

    spoolman = {
      vmid = 200;
      ip = "10.0.46.200";
      cores = 1;
      memory = 512; # MiB
      diskSize = "8G";
      domain = "spools.puccia.org";
      # ephemeral: no data worth keeping, may be rebuilt from scratch.
      # persistent: the reconciler must never destroy it (prevent_destroy).
      lifecycle = "ephemeral";
    };
  };
}
