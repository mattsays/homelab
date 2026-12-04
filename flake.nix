{
  description = "PucciaLab";

  inputs = {
    # Hosts run a released branch, not unstable: a container that rebuilds
    # itself must not move under our feet. Bump this one line to move the fleet.
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.11";

    deploy-rs = {
      url = "github:serokell/deploy-rs";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Generates the Terraform/OpenTofu JSON from Nix instead of writing HCL.
    terranix = {
      url = "github:terranix/terranix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Decrypts the per-service secrets on the host, at activation. The key is
    # pushed by the deploy app and is stable per VMID.
    sops-nix = {
      url = "github:Mic92/sops-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    inputs@{ self, nixpkgs, deploy-rs, terranix, sops-nix, ... }:
    let
      lib = nixpkgs.lib;
      topology = import ./topology.nix;

      mkHost =
        name: _host:
        lib.nixosSystem {
          system = "x86_64-linux";
          # Lets a host reference a pinned input, e.g. inputs.nixpkgs-25-11.
          specialArgs = { inherit inputs; };
          modules = [
            sops-nix.nixosModules.sops
            ./modules/base.nix
            ./hosts/${name}
            # The logical name from topology.nix; Proxmox owns the real
            # hostname, so the fleet needs its own label.
            { services.beszel.agent.environment.SYSTEM_NAME = name; }
          ];
        };

      # The workstation dev shell still ships the tools for the legacy tree
      # (Ansible, OpenTofu) while the containers are being migrated.
      systems = [
        "aarch64-darwin"
        "x86_64-linux"
      ];
      forAllSystems = lib.genAttrs systems;
    in
    {
      # Consumed by tofu/ (generated tfvars) and by the docs.
      inherit topology;


      nixosConfigurations = lib.mapAttrs mkHost topology.hosts // {
        # Bootstrap image: NixOS + sshd + the key, no service. Built once,
        # uploaded as a template, cloned for every container; the service
        # itself arrives with the first deploy.
        base = lib.nixosSystem {
          system = "x86_64-linux";
          # The bootstrap image shares modules/base.nix, which declares the
          # sops key path, so it needs the module too.
          modules = [
            sops-nix.nixosModules.sops
            ./modules/base.nix
          ];
        };
      };

      deploy = import ./deploy.nix {
        inherit
          self
          lib
          deploy-rs
          topology
          ;
      };

      # `nix build .#infra` produces config.tf.json for the Proxmox resources.
      packages = forAllSystems (system: {
        infra = terranix.lib.terranixConfiguration {
          inherit system;
          modules = [ ./infra/default.nix ];
        };
      });

      # One command to reconcile Proxmox and push the NixOS configuration.
      #
      #   nix run                               # everything
      #   nix run .#deploy-all                  # everything
      #   nix run .#deploy -- spoolman          # reconcile, then deploy one service
      #   nix run .#infra-apply                 # only the containers, no deploy
      apps = forAllSystems (
        system:
        let
          pkgs = nixpkgs.legacyPackages.${system};
          json = self.packages.${system}.infra;
          deployPkg = deploy-rs.packages.${system}.default;

          # Shared by every app: locate the repo, refresh the generated JSON and
          # obtain the token. The token comes from the environment, or from the
          # legacy secrets file when running on the workstation.
          preamble = ''
            root="$PWD"
            if [ ! -d "$root/tofu" ]; then
              echo "run this from the repository root" >&2
              exit 1
            fi
            cd "$root/tofu"
            ln -sfn "${json}" config.tf.json
            # Every secret comes from secrets/homelab.yaml, decrypted on this
            # machine and never stored on a host. The key path is explicit:
            # sops does not reliably find the default one.
            sops_key="''${SOPS_AGE_KEY_FILE:-$HOME/.config/sops/age/keys.txt}"
            if [ ! -f "$sops_key" ]; then
              echo "missing age key: $sops_key" >&2
              exit 1
            fi
            secret() {
              SOPS_AGE_KEY_FILE="$sops_key" sops -d --extract "[\"$1\"]" "$root/secrets/homelab.yaml"
            }
            # root@pam password: the device passthrough for the tailscale
            # containers is refused to API tokens.
            TF_VAR_proxmox_password="$(secret proxmox_password)"
            export TF_VAR_proxmox_password

            # An empty plan means nothing is touched: OpenTofu prints
            # "No changes" and returns without asking for confirmation.
            tofu init -input=false -no-color
            tofu plan -input=false -no-color
            # Interactive by default: apply asks before touching anything.
            # HOMELAB_YES=1 skips the question, for unattended runs.
            if [ "''${HOMELAB_YES:-}" = "1" ]; then
              tofu apply -input=false -no-color -auto-approve
            else
              tofu apply -input=false -no-color
            fi
          '';

          infraApply = pkgs.writeShellApplication {
            name = "infra-apply";
            runtimeInputs = [ pkgs.opentofu pkgs.gnugrep pkgs.gnused pkgs.sops ];
            text = "${preamble}";
          };

          # Reconcile first, then hand the node(s) to deploy-rs. With no
          # argument deploy-rs takes every node in the flake.
          orchestrate = name: pkgs.writeShellApplication {
            inherit name;
            runtimeInputs = [ pkgs.opentofu pkgs.gnugrep pkgs.gnused deployPkg pkgs.git pkgs.nix pkgs.openssh pkgs.sops pkgs.jq ];
            text = ''
              ${preamble}
              cd "$root"

              targets() {
                if [ -n "''${1:-}" ]; then
                  echo "$1"
                else
                  nix eval --json "path:$root#topology.hosts" \
                    --apply 'h: builtins.attrNames h' | tr -d '[]"' | tr ',' ' '
                fi
              }

              ip_of() { nix eval --raw "path:$root#topology.hosts.$1.ip"; }

              # A container created by the apply above is still booting when
              # deploy-rs connects. TCP open is not enough: sshd accepts
              # connections before the host keys exist.
              wait_for_ssh() {
                deadline=$((SECONDS + 180))
                while [ "$SECONDS" -lt "$deadline" ]; do
                  if ssh -o BatchMode=yes -o ConnectTimeout=3 -o StrictHostKeyChecking=accept-new \
                      "root@$1" true 2>/dev/null; then
                    return 0
                  fi
                  sleep 3
                done
                echo "ssh login on $1 did not work within 180s" >&2
                return 1
              }

              # The host decrypts its own secrets with this key. It is the only
              # thing the deploy writes before activation; sops-nix does the
              # rest. Stable per VMID, so a rebuilt container keeps its identity.
              push_host_key() {
                host="$1"
                ip="$2"
                vmid=$(nix eval --json "path:$root#topology.hosts.$host.vmid")
                key=$(SOPS_AGE_KEY_FILE="$sops_key" sops -d --extract "[\"host_$vmid\"]" \
                  "$root/secrets/hostkeys.yaml")
                current=$(ssh -n -o BatchMode=yes -o StrictHostKeyChecking=accept-new "root@$ip" \
                  "cat /var/lib/sops-nix/age.key 2>/dev/null" || true)
                [ "$current" = "$key" ] && return 0
                echo "host key -> $host (vmid $vmid)"
                printf '%s\n' "$key" | ssh -T -o BatchMode=yes -o StrictHostKeyChecking=accept-new "root@$ip" \
                  "umask 077; mkdir -p /var/lib/sops-nix; cat > /var/lib/sops-nix/age.key; chmod 0400 /var/lib/sops-nix/age.key"
              }

              for host in $(targets "''${1:-}"); do
                ip=$(ip_of "$host")
                wait_for_ssh "$ip"
                push_host_key "$host" "$ip"
              done

              exec ${deployPkg}/bin/deploy "$root#''${1:-}"
            '';
          };
          # The UPS stack lives on the Proxmox node: it owns the USB device and
          # the shutdown command, so it cannot be a container. This renders the
          # templates in nut/ with the password from sops, installs them, and
          # puts the previous configuration back if a service does not return.
          nutApply = pkgs.writeShellApplication {
            name = "nut-apply";
            runtimeInputs = [ pkgs.openssh pkgs.sops pkgs.python3 pkgs.gnutar pkgs.coreutils ];
            text = ''
              root="$PWD"
              if [ ! -d "$root/nut" ]; then
                echo "run this from the repository root" >&2
                exit 1
              fi
              cd "$root"

              sops_key="''${SOPS_AGE_KEY_FILE:-$HOME/.config/sops/age/keys.txt}"
              if [ ! -f "$sops_key" ]; then
                echo "missing age key: $sops_key" >&2
                exit 1
              fi

              password="$(SOPS_AGE_KEY_FILE="$sops_key" sops -d --extract '["admin_password"]' "$root/secrets/nut.yaml")"
              case "$password" in
                "" | CHANGEME)
                  echo "secrets/nut.yaml still holds the placeholder: set the NUT admin password first" >&2
                  exit 1
                  ;;
              esac

              stage="$(mktemp -d)"
              trap 'rm -rf "$stage"' EXIT

              NUT_ADMIN_PASSWORD="$password" python3 - "$root/nut" "$stage" <<'PYEOF'
import os, pathlib, shutil, sys

src, stage = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2])
password = os.environ["NUT_ADMIN_PASSWORD"]

dest = stage / "etc" / "nut"
dest.mkdir(parents=True)
for f in src.iterdir():
    if f.name == "proxmox-ups-shutdown.sh":
        continue
    text = f.read_text()
    if f.name in ("upsmon.conf", "upsd.users"):
        text = text.replace("CHANGEME", password)
    (dest / f.name).write_text(text)

bin_dir = stage / "usr" / "local" / "bin"
bin_dir.mkdir(parents=True)
shutil.copy2(src / "proxmox-ups-shutdown.sh", bin_dir / "proxmox-ups-shutdown.sh")
PYEOF

              stamp="$(date +%Y%m%d-%H%M%S)"
              echo "backup on the node: /etc/nut.bak-$stamp"
              ssh root@10.0.46.1 "cp -a /etc/nut /etc/nut.bak-$stamp"

              tar -C "$stage" -cf - . | ssh root@10.0.46.1 'tar -C / -xf -'
              ssh root@10.0.46.1 "
                chown root:nut /etc/nut/upsd.users /etc/nut/upsmon.conf
                chmod 0640 /etc/nut/upsd.users /etc/nut/upsmon.conf
                chmod 0755 /usr/local/bin/proxmox-ups-shutdown.sh
                systemctl restart nut-driver@apc.service nut-server.service nut-monitor.service
              "

              sleep 3
              if ! ssh root@10.0.46.1 'systemctl is-active --quiet nut-driver@apc.service nut-server.service nut-monitor.service'; then
                echo "a NUT service is not active; restoring the previous configuration" >&2
                ssh root@10.0.46.1 "rm -rf /etc/nut && mv /etc/nut.bak-$stamp /etc/nut && systemctl restart nut-driver@apc.service nut-server.service nut-monitor.service"
                exit 1
              fi
              echo "NUT updated: driver, server and monitor are active"
            '';
          };
        in
        {
          infra-apply = {
            type = "app";
            program = "${infraApply}/bin/infra-apply";
            meta.description = "Reconcile the Proxmox containers from topology.nix";
          };
          deploy = {
            type = "app";
            program = "${orchestrate "deploy"}/bin/deploy";
            meta.description = "Reconcile Proxmox, then deploy one service or all";
          };
          nut-apply = {
            type = "app";
            program = "${nutApply}/bin/nut-apply";
            meta.description = "Render the node's NUT configuration and install it";
          };
          deploy-all = {
            type = "app";
            program = "${orchestrate "deploy-all"}/bin/deploy-all";
            meta.description = "Reconcile Proxmox, then deploy every service";
          };
          default = self.apps.${system}.deploy-all;
        }
      );

      devShells = forAllSystems (system: {
        default = nixpkgs.legacyPackages.${system}.mkShell {
          packages = with nixpkgs.legacyPackages.${system}; [
            ansible
            ansible-language-server
            opentofu
            opentofu-ls
          ];
        };
      });

      formatter = forAllSystems (system: nixpkgs.legacyPackages.${system}.nixfmt-rfc-style);
    };
}
