# The host prerequisites of Longhorn. #3760 records why each setting exists,
# in "Longhorn on NixOS".
#
# CAUTION: Do not write an overlay for Longhorn. Every part of this module is
# configuration. The only overlay approach (duckfullstop/nixos-longhorn) is
# obsolete.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.homeOps.longhornNode;
in
{
  options.homeOps.longhornNode = {
    initiatorName = lib.mkOption {
      type = lib.types.str;
      example = "iqn.2026-12.io.github.prismatic-koi:node3";
      description = "The iSCSI initiator name of the host. Each host must have a different name.";
    };
  };

  config = {
    # The package alone does not run iscsid. Longhorn needs the daemon.
    services.openiscsi = {
      enable = true;
      name = cfg.initiatorName;
    };

    boot.kernelModules = [
      "iscsi_tcp"
      # Longhorn checks that dm_crypt is loaded. Encrypted volumes need it.
      "dm_crypt"
    ];

    # The Longhorn backup target is an NFS share. Kubelet also mounts the NFS
    # volumes of the apps from NAS0.
    boot.supportedFilesystems = [ "nfs" ];

    # Longhorn checks the host for iscsiadm, mount.nfs, cryptsetup and dmsetup.
    # lvm2 supplies dmsetup.
    environment.systemPackages = [
      pkgs.openiscsi
      pkgs.nfs-utils
      pkgs.cryptsetup
      pkgs.lvm2
    ];

    # The Longhorn pods enter the host mount namespace and find host binaries
    # through /usr/local/bin, which is on the default container PATH. NixOS
    # has no binaries there, so link the directory to the system profile.
    systemd.tmpfiles.rules = [ "L+ /usr/local/bin - - - - /run/current-system/sw/bin/" ];

    assertions = [
      {
        assertion = !config.services.multipath.enable;
        message = "longhorn-node: do not enable services.multipath. Longhorn has a known issue with multipathd: https://longhorn.io/kb/troubleshooting-volume-with-multipath";
      }
    ];
  };
}
