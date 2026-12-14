# Refuse a switch to the configuration of another host (#4428).
{
  config,
  lib,
  pkgs,
  ...
}:
let
  p = config.homeOps.hostnameGuard.paths;
  want = config.networking.hostName;
  q = lib.escapeShellArg;
in
{
  options.homeOps.hostnameGuard.paths = lib.mkOption {
    internal = true;
    type = lib.types.submodule {
      options = lib.genAttrs [
        "hostname"
        "bootedSystem"
        "currentSystem"
        "systemProfile"
        "override"
      ] (_: lib.mkOption { type = lib.types.str; });
    };
    default = {
      hostname = "/proc/sys/kernel/hostname";
      bootedSystem = "/run/booted-system";
      currentSystem = "/run/current-system";
      systemProfile = "/nix/var/nix/profiles/system";
      # /run is a tmpfs, so a reboot removes the file.
      override = "/run/nixos-hostname-change";
    };
    description = "The paths that the hostname check reads. The test in nixos/tests/hostname-guard.nix replaces them.";
  };

  # switch-to-configuration runs the pre-switch checks before the boot loader
  # install and before the activation. If a check fails, it stops.
  config.system.preSwitchChecks.hostnameGuard = ''
    PATH=${lib.makeBinPath [ pkgs.coreutils ]}:$PATH
    new="''${1-}"
    action="''${2-}"
    want=${q want}

    # nixos-install runs `switch-to-configuration boot` in a chroot of the new
    # root. That root has no booted-system link, and the hostname is the
    # hostname of the installer.
    if [ "$action" = boot ] && [ ! -e ${q p.bootedSystem} ]; then
      echo "hostname-guard: ${p.bootedSystem} does not exist. This is an installation, so the hostname check does not apply."
      exit 0
    fi

    running="$(cat ${q p.hostname})"
    if [ "$running" = "$want" ]; then
      echo "hostname-guard: the running hostname is $want. The check passed."
      exit 0
    fi

    # nh runs `switch-to-configuration boot` after a successful
    # `switch-to-configuration switch`. The second call must not need a
    # second override.
    new_real="$(readlink -f "$new" || true)"
    current_real="$(readlink -f ${q p.currentSystem} || true)"
    if [ -n "$new_real" ] && [ "$new_real" = "$current_real" ]; then
      echo "hostname-guard: this configuration is already the current system. The check does not apply."
      exit 0
    fi

    override=${q p.override}
    if [ -f "$override" ] && [ "$(cat "$override")" = "$want" ]; then
      case "$action" in
        switch | boot | test) rm -f "$override" ;;
      esac
      echo "hostname-guard: $override permits the change of the hostname from $running to $want."
      exit 0
    fi

    echo "hostname-guard: ERROR: the switch to this configuration is refused."
    echo "  The running hostname is:       $running"
    echo "  The configuration is for host: $want"
    echo "The switch stopped before the boot loader install and before the activation."
    echo
    echo "If you selected the wrong configuration, run the same command again with --hostname $running."
    echo
    echo "If you want to change the hostname of this host to $want, run this command on this host:"
    echo "  echo $want | sudo tee $override"
    echo "Then run the same command again. The override applies to one switch only. A reboot removes it."
    if [ -f "$override" ]; then
      echo "The file $override holds \"$(cat "$override")\", not \"$want\", so the override does not apply."
    fi

    profile=${q p.systemProfile}
    if [ -n "$new_real" ] && [ "$(readlink -f "$profile" || true)" = "$new_real" ]; then
      gen="$(readlink "$profile")"
      gen="''${gen##*/}"
      gen="''${gen#system-}"
      gen="''${gen%-link}"
      echo
      echo "The system profile points to the refused configuration, generation $gen."
      echo "Run these commands on this host to remove that generation:"
      echo "  sudo nix-env --profile $profile --rollback"
      echo "  sudo nix-env --profile $profile --delete-generations $gen"
    fi
    exit 1
  '';
}
