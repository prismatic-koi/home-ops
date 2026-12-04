# node3: the k3s agent node. It is the pilot node of the NixOS migration (#3760).
#
# CAUTION: Do not deploy this file. Two values are placeholders:
#   - fileSystems."/"
#   - boot.loader.systemd-boot.enable
# They exist only so that system.build.toplevel builds. Step 3 of #3760
# replaces them with the output of nixos-generate-config on node3.
{ inputs, ... }:
{
  imports = [ inputs.sops-nix.nixosModules.sops ];

  nixpkgs.hostPlatform = "x86_64-linux";

  networking.hostName = "node3";

  fileSystems."/" = {
    device = "/dev/disk/by-label/nixos";
    fsType = "ext4";
  };

  boot.loader.systemd-boot.enable = true;

  # sops-nix derives the age identity of this host from the ed25519 host key
  # of this service. If this service is off, sops-nix has no key and decrypts
  # no secret. See nixos/modules/README.md for the bootstrap order.
  services.openssh.enable = true;

  system.stateVersion = "26.05";
}
