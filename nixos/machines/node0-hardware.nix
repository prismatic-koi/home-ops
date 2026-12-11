# CAUTION: Do not deploy this file. It is a placeholder, so that CI builds
# node0. Between the two installation passes, the operator replaces the whole
# file with the output of `nixos-generate-config --show-hardware-config` on
# node0, and merges it (docs/runbooks/nixos-node.md, section 1d).
{ ... }:
{
  fileSystems."/" = {
    device = "/dev/disk/by-label/nixos";
    fsType = "ext4";
  };
}
