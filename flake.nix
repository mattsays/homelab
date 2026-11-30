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
  };

  outputs =
    { self, nixpkgs, deploy-rs, ... }:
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
