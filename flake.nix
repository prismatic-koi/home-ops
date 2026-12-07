{
  description = "NixOS configurations for the cluster0 k3s nodes";

  # The public binary cache that CI fills. Nix uses these settings only if the
  # user accepts the flake configuration (accept-flake-config), and the nix
  # daemon accepts them from that user, for example through trusted-users.
  nixConfig = {
    extra-substituters = [ "https://prismatic-koi-home-ops.cachix.org" ];
    extra-trusted-public-keys = [
      "prismatic-koi-home-ops.cachix.org-1:k5zyaE/khw15PXCmbRhpbo0abev9/4fXkUhG2qxNP4Q="
    ];
  };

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
      nixosConfigurations.node3 = nixpkgs.lib.nixosSystem {
        specialArgs = { inherit inputs; };
        modules = [ ./nixos/machines/node3.nix ];
      };

      # nix flake check builds this, so CI needs no separate node3 build.
      checks.x86_64-linux.node3 = self.nixosConfigurations.node3.config.system.build.toplevel;

      # No host in nixosConfigurations has the server role of k3s-node.nix.
      # This check builds node3 with the server role, so that CI builds the
      # server branch.
      checks.x86_64-linux.node3-server =
        (self.nixosConfigurations.node3.extendModules {
          modules = [ { homeOps.k3sNode.role = nixpkgs.lib.mkForce "server"; } ];
        }).config.system.build.toplevel;
    };
}
