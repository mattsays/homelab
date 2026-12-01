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
    { self, nixpkgs, deploy-rs, terranix, ... }:
    let
      lib = nixpkgs.lib;
      topology = import ./topology.nix;

      mkHost =
        name: _host:
        lib.nixosSystem {
          system = "x86_64-linux";
          modules = [
            ./modules/base.nix
            ./hosts/${name}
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
      #   nix run .#deploy-all                 # everything
      #   nix run .#deploy -- spoolman         # one service
      #   nix run .#infra-apply                # only the containers
      apps = forAllSystems (
        system:
        let
          pkgs = nixpkgs.legacyPackages.${system};
          json = self.packages.${system}.infra;
          deployPkg = deploy-rs.packages.${system}.default;

          # Both apps need the token; it comes from the environment, or from the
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
          '';

          infraApply = pkgs.writeShellApplication {
            name = "infra-apply";
            runtimeInputs = [ pkgs.opentofu pkgs.gnugrep pkgs.gnused ];
            text = ''
              ${preamble}
              tofu init -input=false
              tofu plan -input=false
              tofu apply -input=false
            '';
          };

          mkDeploy = name: pkgs.writeShellApplication {
            inherit name;
            runtimeInputs = [ deployPkg pkgs.git ];
            text = ''
              root="$PWD"
              [ -d "$root/tofu" ] || { echo "run this from the repository root" >&2; exit 1; }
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
            program = "${mkDeploy "deploy"}/bin/deploy";
            meta.description = "Deploy one service (nix run .#deploy -- <name>) or all";
          };
          deploy-all = {
            type = "app";
            meta.description = "Reconcile Proxmox, then deploy every service";
            program = "${
              pkgs.writeShellApplication {
                name = "deploy-all";
                runtimeInputs = [ pkgs.opentofu pkgs.gnugrep pkgs.gnused deployPkg pkgs.git ];
                text = ''
                  ${preamble}
                  tofu init -input=false
                  tofu plan -input=false
                  tofu apply -input=false
                  cd "$root"
                  exec ${deployPkg}/bin/deploy "$root#"
                '';
              }
            }/bin/deploy-all";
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
