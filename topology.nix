# Single source of truth for the NixOS fleet.
#
# Everything that has to agree between Proxmox, Caddy, DNS and Colmena lives
# here: the VMID, the address, the resources, the public name. Adding a service
# means adding one entry plus its host directory.
{
  # The Proxmox node everything lives on.
  node = "puccia";

  # Bootstrap image: built by .github/workflows/build-base-image.yml from
  # nixosConfigurations.base and stored in /var/lib/vz/template/cache/.
  template = "local:vztmpl/nixos-base-x86_64-linux.tar.xz";

  hosts = {
    # Boot order: Proxmox starts lower numbers first and stops them last (same
    # order starts in VMID order). The tiers follow the dependency chain:
    #   0  internal DNS and the network tunnels
    #   1  reverse proxy
    #   2  DDNS and the tailnet exit node
    #   3  identity, before every OIDC client
    #   4-7 the media chain, in dependency order
    #   8  independent services
    #   9  firefox, onboot=0 and started by hand
    caddy = {
      vmid = 201;
      ip = "10.0.46.201";
      cores = 1;
      memory = 512;
      diskSize = "8G";
      domain = "net.puccia.org";
      # holds the ACME account and the certificates
      lifecycle = "persistent";
      # Right after DNS: everything else is reached through the proxy.
      startupOrder = 1;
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
      # Every container resolves through it: start first, stop last.
      startupOrder = 0;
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
      startupOrder = 8;
    };

    vaultwarden = {
      vmid = 205;
      ip = "10.0.46.205";
      cores = 1;
      memory = 512;
      diskSize = "8G";
      domain = "vw.puccia.org";
      # holds the vault database: never destroy
      lifecycle = "persistent";
      startupOrder = 8;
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
      startupOrder = 8;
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
      startupOrder = 8;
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
      startupOrder = 8;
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
      startupOrder = 8;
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
      # The OIDC clients below start after it.
      startupOrder = 3;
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
      startupOrder = 8;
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
      startupOrder = 0;
    };

    exit = {
      vmid = 215;
      ip = "10.0.46.215";
      cores = 1;
      memory = 512;
      diskSize = "8G";
      domain = "exit.puccia.org";
      # advertises itself as an exit node
      lifecycle = "persistent";
      passthrough = [ "/dev/net/tun" ];
      startupOrder = 2;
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
      startupOrder = 0;
    };

    singbox = {
      vmid = 220;
      ip = "10.0.46.220";
      # QUIC runs in userspace: give it two cores, not one.
      cores = 2;
      memory = 512;
      diskSize = "8G";
      domain = "singbox.puccia.org";
      # Holds the ACME certificate for ddns.puccia.org. Recreating the
      # container reissues it, and Let's Encrypt counts duplicate certificates.
      lifecycle = "persistent";
      startupOrder = 0;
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
      startupOrder = 8;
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
      startupOrder = 8;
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
      startupOrder = 9;
    };

    immich = {
      vmid = 219;
      ip = "10.0.46.219";
      cores = 4;
      memory = 4096;
      diskSize = "24G";
      domain = "photos.puccia.org";
      lifecycle = "persistent";
      startupOrder = 8;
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

    # --- Nextcloud --------------------------------------------------------
    #
    # The file cloud. The user data is a volume of its own (docs/nextcloud.md).
    nextcloud = {
      vmid = 222;
      ip = "10.0.46.222";
      cores = 2;
      memory = 3072;
      diskSize = "16G";
      domain = "cloud.puccia.org";
      # holds the database, config.php and the user data
      lifecycle = "persistent";
      startupOrder = 8;
      mountPoints = [
        {
          # The user data volume on data_ssd.
          volume = "data_ssd";
          size = "40G";
          path = "/mnt/ncdata";
          # The nightly PBS snapshot is the local copy; the same data also
          # travels to Backblaze with restic.
          backup = true;
        }
      ];
    };

    # --- RomM -------------------------------------------------------------
    #
    # The ROM library, the scraped metadata and the saves. The library is a
    # 100 GB volume on data_1tb (docs/romm.md).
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
      startupOrder = 8;
      # The library volume (its Proxmox id keeps the VMID it was created under;
      # the volume was re-attached, never copied), plus qBittorrent's `romarr`
      # category directory read-only at the exact path qBittorrent reports so
      # ROMarr can import downloads without a Remote Path Mapping.
      mountPoints = [
        {
          volume = "data_1tb:vm-127-disk-0";
          path = "/mnt/roms";
          backup = false;
        }
        {
          volume = "/srv/media/downloads/torrents/romarr";
          path = "/data/downloads/torrents/romarr";
          readOnly = true;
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
      startupOrder = 2;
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
      # Privileged like the other media hosts: the shared library's ownership
      # is 1:1 with the host uid table, and every consumer must see the same
      # one. nfsd is gone (the library is a host bind mount now), so the
      # privilege is about uid mapping, not the export.
      unprivileged = false;
      # tailscaled would need /dev/net/tun, but the provider's device passthrough
      # makes a *privileged* container refuse to start ("Device /dev/net/tun
      # does not exist"), while the same entry works on an unprivileged one. It
      # comes back only together with the tailnet block in hosts/mediarr, and it
      # has to be solved differently there — or not at all.
      # passthrough = [ "/dev/net/tun" ];
      # The library is mounted once on the node (/srv/media) and bind-mounted
      # into every media host, so one kernel and one page cache own the
      # filesystem. mediarr only reads it: it is the SMB gateway.
      mountPoints = [
        {
          volume = "/srv/media";
          path = "/data";
          readOnly = true;
        }
      ];
      # Media chain: the gateway first, then egress, control and player.
      startupOrder = 4;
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
      # Privileged like every consumer of the library: the volume's ownership
      # is 1:1 with the host, so the uid table must match everywhere. It is no
      # longer for NFS: the library arrives as a host bind mount.
      unprivileged = false;
      # WireGuard runs inside the container, in a namespace of its own. The
      # device is created by the container itself (see hosts/downloadarr): the
      # provider's passthrough refuses to *start* a privileged container
      # ("Device /dev/net/tun does not exist"), the same on mediarr, while it
      # works on an unprivileged one.
      # passthrough = [ "/dev/net/tun" ];
      # The library, read-write: the torrents write here and the imports link
      # from here. Same path as everywhere else, or the *arr databases lose
      # their root folders.
      mountPoints = [
        {
          volume = "/srv/media";
          path = "/data";
        }
      ];
      startupOrder = 5;
    };

    controllarr = {
      vmid = 232;
      ip = "10.0.46.232";
      cores = 1;
      memory = 1024;
      diskSize = "8G";
      domain = "controllarr.puccia.org";
      # holds the Sonarr/Radarr databases and cross-seed state
      lifecycle = "persistent";
      # Privileged like every consumer of the library (uid table consistency);
      # the library itself is a host bind mount, not an NFS one.
      unprivileged = false;
      # Read-write: this is the host that moves finished downloads into the
      # library, with a hard link when the filesystem allows it.
      mountPoints = [
        {
          volume = "/srv/media";
          path = "/data";
        }
      ];
      startupOrder = 6;
    };

    playarr = {
      vmid = 233;
      ip = "10.0.46.233";
      cores = 2;
      memory = 3072;
      # 16G: the system and /config, nothing else — transcodes and prepared
      # downloads live on the scratch volume below. The disk was 32G and was
      # shrunk in place (resize2fs, then lvreduce) when the scratch moved out;
      # Proxmox does not shrink a container disk itself, so this declaration
      # matches the volume that exists.
      diskSize = "16G";
      domain = "player.puccia.org";
      lifecycle = "persistent";
      # Privileged for the pippo NFS mounts (the player is still an NFS
      # client for the remote library) and for the shared volume's uid table.
      # /dev/net/tun and /dev/dri are bind-mounted by hand in
      # /etc/pve/lxc/233.conf, because Proxmox refuses device passthrough on a
      # privileged container; with Quick Sync available Silo transcodes on the
      # iGPU (docs/media.md).
      unprivileged = false;
      # The remote library is still NFS, so the container may mount it.
      mountTypes = [ "nfs" ];
      # The scratch for transcodes and prepared downloads. 64 GB on the SSD,
      # not the library HDD and not the container root: the files are large
      # and disposable, and the HDD has almost no room left.
      mountPoints = [
        {
          volume = "data_ssd";
          size = "64G";
          path = "/mnt/scratch";
          backup = false;
        }
        # The local library, read-only, straight from the host bind mount: no
        # NFS hop, so the player cannot write to it by construction.
        {
          volume = "/srv/media/movies";
          path = "/mnt/media/movies";
          readOnly = true;
        }
        {
          volume = "/srv/media/tvshows";
          path = "/mnt/media/tvshows";
          readOnly = true;
        }
      ];
      startupOrder = 7;
    };

    # --- T3 Code ----------------------------------------------------------
    #
    # The always-on agent environment. Sessions, provider credentials, project
    # checkouts and worktrees live on the 50 GB local-lvm volume, not on the
    # small root disk: agents and tests are greedy and the root only carries
    # NixOS. The volume is disposable from PBS (backup = false), as requested.
    t3code = {
      vmid = 223;
      ip = "10.0.46.223";
      cores = 2;
      memory = 4096;
      diskSize = "16G";
      domain = "t3.puccia.org";
      # Holds the T3 database, provider logins and the projects on the volume.
      lifecycle = "persistent";
      startupOrder = 8;
      mountPoints = [
        {
          volume = "local-lvm";
          size = "50G";
          path = "/mnt/t3code";
          backup = false;
        }
      ];
    };

    # --- Course hub -------------------------------------------------------
    #
    # Static site served by nginx. Content is published by Courses/publish.sh
    # into /srv/courses/releases and selected by the current symlink; the
    # container itself only carries the web server and rsync.
    courses = {
      vmid = 224;
      ip = "10.0.46.224";
      cores = 1;
      memory = 512;
      diskSize = "8G";
      domain = "courses.puccia.org";
      # Holds the built site releases; republish after recreating.
      lifecycle = "persistent";
      startupOrder = 8;
    };

    # --- Pinyin Studio ----------------------------------------------------
    #
    # Portable Pinyin Studio app (Chinese exam prep) with server-side progress
    # persisted to /srv/chinese/progressi.json.
    chinese = {
      vmid = 226;
      ip = "10.0.46.226";
      cores = 1;
      memory = 512;
      diskSize = "8G";
      domain = "chinese.puccia.org";
      # Holds /srv/chinese/progressi.json and uploaded app bundle.
      lifecycle = "persistent";
      startupOrder = 8;
    };

    # --- Wallos -----------------------------------------------------------
    #
    # Subscription tracker with Kanidm OIDC and ntfy renewal notifications.
    wallos = {
      vmid = 227;
      ip = "10.0.46.227";
      cores = 1;
      memory = 512;
      diskSize = "8G";
      domain = "subs.puccia.org";
      # Holds /var/lib/wallos (SQLite database and uploaded logos).
      lifecycle = "persistent";
      startupOrder = 8;
    };

    # --- Remote Linux builder ---------------------------------------------
    #
    # x86_64-linux builder for the Mac (nix-darwin distributedBuilds) and heavy
    # derivations like silo-server. LXC shares the host kernel so RAM is only
    # consumed on demand; infra/default.nix sets swap = memory (8G + 8G).
    builder = {
      vmid = 225;
      ip = "10.0.46.225";
      cores = 4;
      memory = 8192;
      diskSize = "50G";
      domain = "builder.puccia.org";
      # Only holds the /nix/store build cache; safe to recreate.
      lifecycle = "ephemeral";
      startupOrder = 8;
    };

  };
}
