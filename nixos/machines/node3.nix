# node3: the k3s agent node. It is the pilot node of the NixOS migration (#3760).
#
# CAUTION: Do not deploy this file. Two values are placeholders:
#   - fileSystems."/"
#   - boot.loader.systemd-boot.enable
# They exist only so that system.build.toplevel builds. Step 3 of #3760
# replaces them with the output of nixos-generate-config on node3.
{ inputs, ... }:
{
  imports = [
    inputs.sops-nix.nixosModules.sops
    ../modules/k3s-node.nix
    ../modules/longhorn-node.nix
  ];

  nixpkgs.hostPlatform = "x86_64-linux";

  networking.hostName = "node3";

  homeOps.k3sNode = {
    role = "agent";
    nodeIP = "10.87.42.103";
  };

  homeOps.longhornNode.initiatorName = "iqn.2026-12.io.github.prismatic-koi:node3";

  fileSystems."/" = {
    device = "/dev/disk/by-label/nixos";
    fsType = "ext4";
  };

  boot.loader.systemd-boot.enable = true;

  services.openssh.enable = true;

  # sops-nix decrypts only with the hybrid post-quantum age identity in
  # keyFile. The install pre-seeds that file (nixos/modules/README.md).
  # Keep sshKeyPaths empty. With openssh on, sops-nix adds the ed25519 host
  # key by default, and that key gives a classic X25519 identity. Do not set
  # generateKey: it creates a classic key.
  sops.age = {
    sshKeyPaths = [ ];
    keyFile = "/var/lib/sops-nix/key.txt";
  };

  system.stateVersion = "26.05";
}
