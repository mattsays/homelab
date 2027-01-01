# Proxmox resources for the NixOS fleet, generated from topology.nix.
#
# Terranix turns this into config.tf.json; OpenTofu applies it. There is no HCL
# and no tfvars: adding a container is a line in topology.nix.
#
# The PBS storage is not here on purpose: the provider's pbs resource has no
# port attribute, and ours is reached through the proxy on 443, so it stays in
# /etc/pve/storage.cfg.
{ lib, ... }:
let
  topology = import ../topology.nix;

  mkContainer = name: host: {
    resource.proxmox_virtual_environment_container.${name} = {
      node_name = topology.node;
      vm_id = host.vmid;
      # One documented exception in the fleet: the kernel's nfsd is not
      # namespaced, so a container that serves NFS cannot be unprivileged.
      # A host asks for it in topology.nix and pays for it in review.
      unprivileged = host.unprivileged or true;

      # `nesting` is for the container runtimes; `mount` is what allows an NFS
      # mount inside the container at all, Proxmox refuses the type otherwise.
      # One block, not two: the provider takes a single `features` and refuses
      # a list of them.
      features = [
        ({ nesting = true; } // lib.optionalAttrs (host ? mountTypes) { mount = host.mountTypes; })
      ];
      cpu = [ { cores = host.cores; } ];
      memory = [
        {
          dedicated = host.memory;
          # Matches what pct create sets; without it the plan drops swap to 0.
          swap = host.memory;
        }
      ];

      disk = [
        {
          datastore_id = "local-lvm";
          size = lib.toInt (lib.removeSuffix "G" host.diskSize);
        }
      ];

      operating_system = [
        {
          template_file_id = topology.template;
          # Makes PVE::LXC::Setup::NixOS write the systemd-networkd
          # configuration; with "unmanaged" the interface stays down.
          type = "nixos";
        }
      ];

      initialization = [
        {
          hostname = name;
          # The internal resolver, derived from topology: a container created
          # with the dead Pi-hole address only worked because base.nix points
          # systemd-resolved at the DNS host anyway.
          dns = [ { servers = [ topology.hosts.dns.ip ]; } ];
          ip_config = [
            {
              ipv4 = [
                {
                  address = "${host.ip}/24";
                  gateway = "10.0.46.1";
                }
              ];
            }
          ];
        }
      ];

      network_interface = [
        {
          name = "eth0";
          bridge = "vmbr1";
        }
      ];

      # PVE's defaults, stated explicitly so the plan does not try to remove
      # them on an imported container.
      console = [
        {
          enabled = true;
          type = "tty";
          tty_count = 2;
        }
      ];

      description = "nixos/${name} — ${host.domain} — generated from topology.nix";
      tags = [
        "nixos"
        "tofu"
        name
      ];

      # Start at boot unless the host says otherwise (the firefox browser is
      # started by hand). `started` is only used at creation: after that the
      # power state is a human decision, so an apply does not fight it.
      start_on_boot = host.startOnBoot or true;
      started = host.started or true;
    }
    // lib.optionalAttrs (host ? mountPoints) {
      # Extra volumes and bind mounts. A `volume` is either an existing PVE
      # volume ID, a datastore ID (then `size` allocates a new volume), or an
      # absolute host path: the provider turns the last one into a bind mount
      # of a directory the node already has (here: the library mounted at
      # /srv/media, docs/media.md). `backup` and `size` only exist for storage
      # volumes; `readOnly` is the kernel-enforced ro of the bind for the
      # player, and of the SMB gateway's view for mediarr.
      mount_point = map (
        mp:
        { volume = mp.volume; path = mp.path; }
        // lib.optionalAttrs (!(lib.hasPrefix "/" mp.volume)) (
          { backup = mp.backup or true; } // lib.optionalAttrs (mp ? size) { inherit (mp) size; }
        )
        // lib.optionalAttrs (mp ? readOnly) { read_only = mp.readOnly; }
      ) host.mountPoints;
    }
    // lib.optionalAttrs (host ? passthrough) {
      # Devices a container needs, e.g. /dev/net/tun for tailscaled. The mode
      # is explicit because unprivileged containers do not map the owner.
      device_passthrough = map (path: {
        inherit path;
        mode = "0666";
      }) host.passthrough;
    }
    // lib.optionalAttrs (host ? startupOrder) {
      # Boot ordering from topology.nix: lower starts first and stops last.
      startup = [
        {
          order = toString host.startupOrder;
        }
      ];
    }
    // {
      # Always present, whatever else the host declares: this is the guard
      # that stops a plan from recreating a container that holds state.
      lifecycle = [
        {
          prevent_destroy = host.lifecycle == "persistent";

          # Proxmox does not record which image a container came from, so an
          # imported container always looks like it needs replacing. The
          # template matters only at creation time.
          ignore_changes = [
            "operating_system[0].template_file_id"
            "started"
          ];
        }
      ];
    };
  };
in
lib.recursiveUpdate
  {
    # Without this OpenTofu would not know where to fetch the provider from.
    terraform = {
      required_version = ">= 1.8";
      required_providers.proxmox = {
        source = "bpg/proxmox";
        version = "~> 0.124";
      };
    };

    provider.proxmox = {
      # Direct IP avoids a bootstrap dependency on the dns container; Let's
      # Encrypt cannot issue for private IPs, while Caddy verifies TLS via SNI.
      endpoint = "https://10.0.46.1:8006/";
      # Password, not an API token: Proxmox refuses device passthrough to any
      # token, including a root@pam one ("only allowed for root@pam").
      username = "root@pam";
      password = "\${var.proxmox_password}";
      insecure = true;
    };

    # Passed as TF_VAR_proxmox_password from secrets/homelab.yaml at plan/apply
    # time, so it never lands in the generated JSON.
    variable.proxmox_password = {
      type = "string";
      sensitive = true;
    };

    # The node's own resolver: the lab DNS first, a public one as the fallback
    # for when that container is down. Terraform has no import here yet; it is
    # created by the first apply, which is a PUT of the same settings.
    resource.proxmox_virtual_environment_dns.node = {
      node_name = topology.node;
      domain = "puccia.org";
      servers = [
        topology.hosts.dns.ip
        "1.1.1.1"
      ];
    };

  }
  (
    lib.foldl' (acc: name: lib.recursiveUpdate acc (mkContainer name topology.hosts.${name})) { } (
      builtins.attrNames topology.hosts
    )
  )
