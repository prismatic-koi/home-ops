# node3: the k3s agent node. It is the pilot node of the NixOS migration (#3760).
{ inputs, ... }:
{
  imports = [
    ./node3-hardware.nix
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

  # extraSetFlags apply at every boot, through tailscaled-set.
  # NixOS uses extraUpFlags only in tailscaled-autoconnect, which needs
  # authKeyFile. This file sets no authKeyFile, so extraUpFlags do not apply
  # at boot, and the operator runs `tailscale up` by hand, with the flags of
  # docs/runbooks/tailnet-control-plane-access.md.
  # If you add authKeyFile, remove --advertise-tags: headscale refuses it
  # together with a preauth key. Do not add --login-server: its domain is
  # SECRET_PUBLIC_DOMAIN, and this repository is public.
  services.tailscale = {
    enable = true;
    extraSetFlags = [ "--accept-dns=false" ];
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

  boot.loader.systemd-boot.enable = true;
  boot.loader.efi.canTouchEfiVariables = true;

  # Intel CPU microcode, and firmware for the i915 GPU.
  hardware.enableRedistributableFirmware = true;

  # sops-nix decrypts only with the hybrid post-quantum age identity in
  # keyFile. The installation pre-seeds that file (nixos/modules/README.md).
  # Keep sshKeyPaths empty. If openssh is enabled, sops-nix adds the ed25519 host
  # key by default, and that key gives a classic X25519 identity. Do not set
  # generateKey: it creates a classic key.
  sops.age = {
    sshKeyPaths = [ ];
    keyFile = "/var/lib/sops-nix/key.txt";
  };

  system.stateVersion = "26.05";
}
