# Single source of truth for the NixOS fleet.
#
# Everything that has to agree between Proxmox, Caddy, DNS and deploy-rs lives
# here: the VMID, the address, the resources, the public name. Adding a service
# means adding one entry plus its host directory.
{
  hosts = {
    spoolman = {
      vmid = 200;
      ip = "10.0.46.200";
      cores = 1;
      memory = 512; # MiB
      diskSize = "8G";
      domain = "spools.puccia.org";
    };
  };
}
