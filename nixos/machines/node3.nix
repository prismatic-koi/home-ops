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
    ../modules/base-node.nix
    ../modules/k3s-node.nix
    ../modules/longhorn-node.nix
  ];

  nixpkgs.hostPlatform = "x86_64-linux";

  networking.hostName = "node3";

  # If useDHCP is true for every interface, dhcpcd also asks for an address
  # on the Cilium devices (lxc*, cilium_*).
  networking.useDHCP = false;
  networking.interfaces.eno1.useDHCP = true;
  networking.wireless.enable = false;

  # NixOS uses extraUpFlags only in tailscaled-autoconnect, which needs
  # authKeyFile. This file sets no authKeyFile, so the operator runs
  # `tailscale up` by hand, with the flags of
  # docs/runbooks/tailnet-control-plane-access.md.
  # If you add authKeyFile, remove --advertise-tags: headscale refuses it
  # together with a preauth key. Do not add --login-server: its domain is
  # SECRET_PUBLIC_DOMAIN, and this repository is public.
  services.tailscale = {
    enable = true;
    extraUpFlags = [
      "--accept-dns=false"
      "--advertise-tags=tag:ts-node"
    ];
  };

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
