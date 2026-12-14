{
  description = "NixOS configurations for the cluster0 k3s nodes";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.11";

    sops-nix = {
      url = "github:Mic92/sops-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    { self, nixpkgs, ... }@inputs:
    {
      nixosConfigurations.node0 = nixpkgs.lib.nixosSystem {
        specialArgs = { inherit inputs; };
        modules = [ ./nixos/machines/node0.nix ];
      };

      nixosConfigurations.node1 = nixpkgs.lib.nixosSystem {
        specialArgs = { inherit inputs; };
        modules = [ ./nixos/machines/node1.nix ];
      };

      nixosConfigurations.node2 = nixpkgs.lib.nixosSystem {
        specialArgs = { inherit inputs; };
        modules = [ ./nixos/machines/node2.nix ];
      };

      nixosConfigurations.node3 = nixpkgs.lib.nixosSystem {
        specialArgs = { inherit inputs; };
        modules = [ ./nixos/machines/node3.nix ];
      };

      # nix flake check builds these, so CI needs no separate host build.
      # node0, node1 and node2 build the server role of k3s-node.nix, and node3
      # the agent role.
      checks.x86_64-linux.node0 = self.nixosConfigurations.node0.config.system.build.toplevel;
      checks.x86_64-linux.node1 = self.nixosConfigurations.node1.config.system.build.toplevel;
      checks.x86_64-linux.node2 = self.nixosConfigurations.node2.config.system.build.toplevel;
      checks.x86_64-linux.node3 = self.nixosConfigurations.node3.config.system.build.toplevel;
      checks.x86_64-linux.hostname-guard = import ./nixos/tests/hostname-guard.nix {
        nodeConfig = self.nixosConfigurations.node1;
        pkgs = nixpkgs.legacyPackages.x86_64-linux;
      };
    };
}
