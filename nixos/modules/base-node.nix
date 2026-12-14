# Host settings for every cluster0 node. Put a setting here only if every
# node needs it, whatever its k3s role or its hardware.
{ config, pkgs, ... }:
{
  imports = [ ./hostname-guard.nix ];

  users.users.ben = {
    isNormalUser = true;
    extraGroups = [ "wheel" ];
    # https://github.com/prismatic-koi.keys
    openssh.authorizedKeys.keys = [
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIPx/JQd1q4OMrY/RL0vxQ9BNoIScOaeLzPzCu6VFYPvc"
    ];
  };

  # ben has no password, so sudo must not ask for one. Do not add a password
  # or a password hash for any user: this repository is public.
  security.sudo.wheelNeedsPassword = false;

  # The operator deploys with `nh os switch --target-host` or `nh os boot
  # --target-host` as a wheel user. The nix daemon on the target accepts the
  # unsigned closure only from a trusted user. A trusted user is equal to
  # root, but wheel already has sudo with no password, so this gives no new
  # privilege.
  nix.settings.trusted-users = [ "@wheel" ];

  services.openssh = {
    enable = true;
    settings = {
      PasswordAuthentication = false;
      KbdInteractiveAuthentication = false;
    };
  };

  environment.systemPackages = [
    pkgs.neovim
    pkgs.htop
    pkgs.net-tools
    pkgs.intel-gpu-tools
    # `nh os switch --target-host` and `nh os boot --target-host` run dix on
    # the target host to show the package diff. They need dix 3.0.0 or later.
    pkgs.dix
  ];

  # Cilium runs the bandwidth manager with BBR (bandwidthManager.bbr).
  boot.kernelModules = [ "tcp_bbr" ];

  # Kubelet removes unused images only when the image filesystem is more
  # than 85 % full.
  systemd.services.k3s-image-prune = {
    description = "Remove the container images that no container uses";
    after = [ "k3s.service" ];
    requisite = [ "k3s.service" ];
    serviceConfig = {
      Type = "oneshot";
      ExecStart = "${config.services.k3s.package}/bin/k3s crictl rmi --prune";
    };
  };

  systemd.timers.k3s-image-prune = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnCalendar = "weekly";
      AccuracySec = "1h";
      Persistent = true;
      RandomizedDelaySec = 6000;
    };
  };

  assertions = [
    {
      assertion = !config.services.prometheus.exporters.node.enable;
      message = "base-node: do not enable services.prometheus.exporters.node. The node-exporter DaemonSet of kube-prometheus-stack listens on port 9100 of the host network.";
    }
  ];
}
