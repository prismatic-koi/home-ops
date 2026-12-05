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
