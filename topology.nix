# Single source of truth for the NixOS fleet.
#
# Everything that has to agree between Proxmox, Caddy, DNS and deploy-rs lives
# here: the VMID, the address, the resources, the public name. Adding a service
# means adding one entry plus its host directory.
{
  # Bootstrap image: built once from nixosConfigurations.base and uploaded to
  # /var/lib/vz/template/cache/ on the node.
  # The Proxmox node everything lives on.
  node = "puccia";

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

    vaultwarden = {
      vmid = 205;
      ip = "10.0.46.205";
      cores = 1;
      memory = 512;
      diskSize = "8G";
      # temporary: becomes vw.puccia.org when the old instance is retired
      domain = "vw2.puccia.org";
      # holds the vault database: never destroy
      lifecycle = "persistent";
    };

    ntfy = {
      vmid = 206;
      ip = "10.0.46.206";
      cores = 1;
      memory = 512;
      diskSize = "8G";
      domain = "ntfy.puccia.org";
      # holds user.db: the users, their tokens and the topic ACLs
      lifecycle = "persistent";
    };

    searxng = {
      vmid = 207;
      ip = "10.0.46.207";
      cores = 1;
      memory = 1024;
      diskSize = "8G";
      domain = "search.puccia.org";
      # settings are generated, the cache is disposable: nothing to keep
      lifecycle = "ephemeral";
    };

    homebox = {
      vmid = 208;
      ip = "10.0.46.208";
      cores = 1;
      memory = 512;
      diskSize = "8G";
      domain = "inventory.puccia.org";
      # holds the inventory database and the item photos
      lifecycle = "persistent";
    };

    scrutiny = {
      vmid = 209;
      ip = "10.0.46.209";
      cores = 2;
      # the hub plus its local InfluxDB
      memory = 1024;
      diskSize = "8G";
      domain = "smart.puccia.org";
      # holds the SMART history database (SQLite)
      lifecycle = "persistent";
    };

    myspeed = {
      vmid = 210;
      ip = "10.0.46.210";
      cores = 1;
      memory = 1024;
      diskSize = "8G";
      domain = "fast.puccia.org";
      # holds the speed test history database
      lifecycle = "persistent";
    };

    kanidm = {
      vmid = 212;
      ip = "10.0.46.212";
      cores = 1;
      memory = 1024;
      diskSize = "8G";
      domain = "id.puccia.org";
      # holds the identities, the webauthn credentials and the OIDC clients
      lifecycle = "persistent";
    };

    couchdb = {
      vmid = 213;
      ip = "10.0.46.213";
      cores = 1;
      memory = 1024;
      diskSize = "10G";
      domain = "couchdb.puccia.org";
      # holds the Obsidian sync database (3.6 GB)
      lifecycle = "persistent";
    };

    tailscale = {
      vmid = 214;
      ip = "10.0.46.214";
      cores = 1;
      memory = 512;
      diskSize = "8G";
      domain = "tailscale.puccia.org";
      # the node identity (address in the tailnet) lives in tailscaled.state
      lifecycle = "persistent";
      passthrough = [ "/dev/net/tun" ];
    };

    exit = {
      vmid = 215;
      ip = "10.0.46.215";
      cores = 1;
      memory = 512;
      diskSize = "8G";
      domain = "exit.puccia.org";
      # advertises itself as an exit node: same identity as CT 110
      lifecycle = "persistent";
      passthrough = [ "/dev/net/tun" ];
    };

    wireguard = {
      vmid = 221;
      ip = "10.0.46.221";
      cores = 1;
      memory = 512;
      diskSize = "8G";
      domain = "wireguard.puccia.org";
      # holds nothing but keys that already live in sops
      lifecycle = "ephemeral";
    };

    singbox = {
      vmid = 220;
      ip = "10.0.46.220";
      # QUIC runs in userspace: one core was already the next suspect on the
      # container this host replaces.
      cores = 2;
      memory = 512;
      diskSize = "8G";
      domain = "singbox.puccia.org";
      # Holds the ACME certificate for ddns.puccia.org. Recreating the
      # container reissues it, and Let's Encrypt counts duplicate certificates.
      lifecycle = "persistent";
    };

    anki = {
      vmid = 216;
      ip = "10.0.46.216";
      cores = 1;
      memory = 512;
      diskSize = "8G";
      domain = "anki.puccia.org";
      # holds the synchronized collections and their media
      lifecycle = "persistent";
    };

    peanut = {
      vmid = 217;
      ip = "10.0.46.217";
      cores = 1;
      memory = 1024;
      diskSize = "8G";
      domain = "nut.puccia.org";
      # the container keeps a small config volume, the rest is in the browser
      lifecycle = "persistent";
    };

    firefox = {
      vmid = 218;
      ip = "10.0.46.218";
      cores = 1;
      memory = 2048;
      diskSize = "8G";
      domain = "firefox.puccia.org";
      # a browser used now and then: never at boot, only when asked
      startOnBoot = false;
      lifecycle = "persistent";
    };

    immich = {
      vmid = 219;
      ip = "10.0.46.219";
      cores = 4;
      memory = 4096;
      diskSize = "24G";
      domain = "photos.puccia.org";
      lifecycle = "persistent";
      # The library and the database dumps live on their own volume. It is
      # excluded from PBS on purpose: photos and dumps go to Backblaze.
      mountPoints = [
        {
          volume = "data_ssd:vm-219-disk-1";
          path = "/mnt/cloud";
          backup = false;
        }
      ];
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

  };
}
