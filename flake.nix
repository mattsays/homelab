{
  description = "Homelab — one NixOS container per service";

  inputs = {
    # Hosts run a released branch, not unstable: a container that rebuilds
    # itself must not move under our feet. Bump this one line to move the fleet.
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.05";

    deploy-rs = {
      url = "github:serokell/deploy-rs";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Generates the Terraform/OpenTofu JSON from Nix instead of writing HCL.
    terranix = {
      url = "github:terranix/terranix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    inputs@{ self, nixpkgs, deploy-rs, terranix, ... }:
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
          modules = [ ./modules/base.nix ];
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
            if [ -z "''${TF_VAR_proxmox_token:-}" ] && [ -f "$root/terraform/secrets.tfvars" ]; then
              eval "$(grep -E '^token_(id|secret)' "$root/terraform/secrets.tfvars" \
                | sed -E 's/^token_id *= *"?([^"]*)"?/TID=\1/; s/^token_secret *= *"?([^"]*)"?/TSEC=\1/')"
              export TF_VAR_proxmox_token="$TID=$TSEC"
            fi
            if [ -z "''${TF_VAR_proxmox_token:-}" ]; then
              echo "set TF_VAR_proxmox_token=user@realm!tokenid=secret" >&2
              exit 1
            fi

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
            runtimeInputs = [ pkgs.opentofu pkgs.gnugrep pkgs.gnused ];
            text = "${preamble}";
          };

          # Reconcile first, then hand the node(s) to deploy-rs. With no
          # argument deploy-rs takes every node in the flake.
          orchestrate = name: pkgs.writeShellApplication {
            inherit name;
            runtimeInputs = [ pkgs.opentofu pkgs.gnugrep pkgs.gnused deployPkg pkgs.git pkgs.nix pkgs.openssh ];
            text = ''
              ${preamble}
              cd "$root"

              # A container created by the apply above is still booting when
              # deploy-rs connects. Wait for sshd instead of failing.
              # TCP open is not enough: sshd accepts connections before the
              # host keys exist. Wait until a real login succeeds.
              wait_for_ssh() {
                deadline=$((SECONDS + 180))
                while [ "$SECONDS" -lt "$deadline" ]; do
                  if ssh -o BatchMode=yes -o ConnectTimeout=3 -o StrictHostKeyChecking=no \
                      "root@$1" true 2>/dev/null; then
                    return 0
                  fi
                  sleep 3
                done
                echo "ssh login on $1 did not work within 180s" >&2
                return 1
              }

              if [ -n "''${1:-}" ]; then
                wait_for_ssh "$(nix eval --raw "path:$root#topology.hosts.$1.ip")"
              else
                for ip in $(nix eval --json "path:$root#topology.hosts" \
                  --apply 'h: map (x: x.ip) (builtins.attrValues h)' \
                  | tr -d '[]"' | tr ',' ' '); do
                  wait_for_ssh "$ip"
                done
              fi

              exec ${deployPkg}/bin/deploy "$root#''${1:-}"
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
