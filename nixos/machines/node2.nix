# node2: a k3s server and etcd member. It is the first server of the NixOS
# migration (#3760, step 5).
{ inputs, ... }:
{
  imports = [
    ./node2-hardware.nix
    inputs.sops-nix.nixosModules.sops
    ../modules/base-node.nix
    ../modules/k3s-node.nix
    ../modules/longhorn-node.nix
  ];

  nixpkgs.hostPlatform = "x86_64-linux";

  networking.hostName = "node2";

  # If useDHCP is true for every interface, dhcpcd also asks for an address
  # on the Cilium devices (lxc*, cilium_*).
  networking.useDHCP = false;
  networking.interfaces.enp88s0.useDHCP = true;
  networking.wireless.enable = false;

  # A server advertises the VIP route to the tailnet, so the host must forward
  # packets (useRoutingFeatures). The tag tag:ts-cp comes from the preauth key
  # (docs/runbooks/tailnet-control-plane-access.md).
  # extraSetFlags apply at every boot, through tailscaled-set. This file sets
  # no authKeyFile, so the operator runs `tailscale up` by hand.
  # Do not add --advertise-tags: headscale refuses it together with a preauth
  # key. Do not add --login-server: its domain is SECRET_PUBLIC_DOMAIN, and
  # this repository is public.
  services.tailscale = {
    enable = true;
    useRoutingFeatures = "server";
    extraSetFlags = [
      "--accept-dns=false"
      "--advertise-routes=10.87.42.2/32"
    ];
  };

  homeOps.k3sNode = {
    role = "server";
    nodeIP = "10.87.42.102";
  };

  homeOps.longhornNode.initiatorName = "iqn.2026-12.io.github.prismatic-koi:node2";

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

  # The release of the first installation. Do not change it later.
  system.stateVersion = "26.11";
}
