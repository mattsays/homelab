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

    # --- Nextcloud: replaces CT 124 (Nextcloud AIO) ----------------------
    #
    # The file cloud. The user data is a volume of its own: it is copied from
    # CT 124's at the cutover (1.1 GB), so the old container stays complete
    # until the new one is verified (docs/nextcloud.md).
    nextcloud = {
      vmid = 222;
      ip = "10.0.46.222";
      cores = 2;
      memory = 3072;
      diskSize = "16G";
      domain = "cloud.puccia.org";
      # holds the database, config.php and the user data
      lifecycle = "persistent";
      mountPoints = [
        {
          # A fresh volume on data_ssd: the old 100 GB one stays with CT 124
          # for the rollback and is released afterwards. Thin provisioned, so
          # only the used blocks are allocated.
          volume = "data_ssd";
          size = "40G";
          path = "/mnt/ncdata";
          # The nightly PBS snapshot is the local copy; the same data also
          # travels to Backblaze with restic.
          backup = true;
        }
      ];
    };

    # --- RomM: replaces CT 127 (Docker + MariaDB) ------------------------
    #
    # The ROM library, the scraped metadata and the saves. The library is a
    # 100 GB volume on data_1tb that already belongs to CT 127; it moves by
    # being detached and re-attached, never copied: the datastore is at 96%
    # and has no room for a second copy.
    romm = {
      vmid = 240;
      ip = "10.0.46.240";
      cores = 2;
      # PostgreSQL, Redis, gunicorn with two workers, the RQ worker, the
      # scheduler and the library watcher, in one container.
      memory = 2048;
      diskSize = "16G";
      domain = "romm.puccia.org";
      # The library and the database: neither is rebuilt by a deploy.
      lifecycle = "persistent";
      # CT 127's 100 GB volume, moved by being detached and re-attached. The
      # throwaway volume the rehearsal ran on is replaced by this one in place
      # (docs/romm.md).
      mountPoints = [
        {
          volume = "data_1tb:vm-127-disk-0";
          path = "/mnt/roms";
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

    # --- the media stack: one host per job (docs/media.md) ----------------
    #
    # The names end in -arr the way the applications do; the prefix says what
    # each one is for, not what it plays.

    mediarr = {
      vmid = 230;
      ip = "10.0.46.230";
      cores = 1;
      memory = 512;
      diskSize = "8G";
      domain = "mediarr.puccia.org";
      # Holds the library: 768 GB of media and the *arr databases' references.
      # prevent_destroy is what makes an accidental replace impossible — the
      # provider deletes mount point volumes together with the container.
      lifecycle = "persistent";
      # The only privileged container in the fleet: the kernel's nfsd is not
      # namespaced, so an unprivileged container cannot be an NFS server.
      # Nothing else runs here — no HTTP, no parser, no torrent client.
      unprivileged = false;
      # tailscaled would need /dev/net/tun, but the provider's device passthrough
      # makes a *privileged* container refuse to start ("Device /dev/net/tun
      # does not exist"), while the same entry works on an unprivileged one. It
      # comes back only together with the tailnet block in hosts/mediarr, and it
      # has to be solved differently there — or not at all.
      # passthrough = [ "/dev/net/tun" ];
      # The library volume, referenced by id. It was CT 105's: the swap was a
      # change of volume id applied in place — no destroy, no copy.
      mountPoints = [
        {
          # A throwaway volume, created by the provider as part of the container.
          # The real one is referenced by its own id and swapped in place at the
          # cutover — never through a destroy, because the provider deletes the
          # mount point volumes together with the container.
          volume = "data_1tb:vm-105-disk-0";
          path = "/data";
          backup = false;
        }
      ];
      # mountPoints = [
      #   {
      #     volume = "data_1tb:vm-105-disk-0";
      #     path = "/data";
      #     backup = false;
      #   }
      # ];
      startupOrder = 1;
    };

    downloadarr = {
      vmid = 231;
      ip = "10.0.46.231";
      cores = 1;
      memory = 1536;
      diskSize = "8G";
      domain = "downloadarr.puccia.org";
      # holds the torrents' state and the *arr databases' download history
      lifecycle = "persistent";
      # Privileged because an unprivileged container cannot mount nfs at all on
      # this kernel: the mount syscall is refused before it leaves the container,
      # whatever the NFS version and whatever `features: mount=nfs` says.
      unprivileged = false;
      # WireGuard runs inside the container, in a namespace of its own. The
      # device is created by the container itself (see hosts/downloadarr): the
      # provider's passthrough refuses to *start* a privileged container
      # ("Device /dev/net/tun does not exist"), the same on mediarr, while it
      # works on an unprivileged one.
      # passthrough = [ "/dev/net/tun" ];
      # the library arrives over NFS from mediarr
      mountTypes = [ "nfs" ];
      startupOrder = 2;
    };

    controllarr = {
      vmid = 232;
      ip = "10.0.46.232";
      cores = 1;
      memory = 1024;
      diskSize = "8G";
      domain = "controllarr.puccia.org";
      # TEMPORARY: recreated from scratch to test the declarative chain.
      lifecycle = "ephemeral";
      # Privileged because an unprivileged container cannot mount nfs on this
      # kernel: the mount syscall is refused before it leaves the container,
      # whatever the NFS version and whatever `features: mount=nfs` says.
      unprivileged = false;
      mountTypes = [ "nfs" ];
      startupOrder = 3;
    };

    playarr = {
      vmid = 233;
      ip = "10.0.46.233";
      cores = 2;
      memory = 3072;
      diskSize = "16G";
      domain = "player.puccia.org";
      lifecycle = "persistent";
      unprivileged = false;
      mountTypes = [ "nfs" ];
      # Quick Sync cannot be passed through here: the container must stay
      # privileged to mount NFS, and Proxmox refuses device passthrough on a
      # privileged container ("Device /dev/dri/renderD128 does not exist").
      # The player therefore transcodes on the CPU. Revisit if the NFS mount
      # moves to the host or the container becomes unprivileged.
      startupOrder = 4;
    };

  };
}
