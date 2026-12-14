# Runs the pre-switch checks of node1 against fake system paths. The test
# replaces the paths with relative paths in the build directory, because the
# build sandbox gives no access to /run or /proc of the build host.
{ nodeConfig, pkgs }:
let
  guarded = nodeConfig.extendModules {
    modules = [
      {
        homeOps.hostnameGuard.paths = {
          hostname = "t/hostname";
          bootedSystem = "t/booted-system";
          currentSystem = "t/current-system";
          systemProfile = "t/profiles/system";
          override = "t/override";
        };
      }
    ];
  };
  checks = guarded.config.system.preSwitchChecksScript;
  want = guarded.config.networking.hostName;
in
pkgs.runCommand "hostname-guard-test" { } ''
  set -u
  checks=${checks}
  want=${want}

  reset() {
    rm -rf t
    mkdir -p t/old t/new t/profiles
    echo "$1" > t/hostname
    ln -s "$PWD/t/old" t/booted-system
    ln -s "$PWD/t/old" t/current-system
    ln -s "$PWD/t/old" t/profiles/system-1-link
    ln -s system-1-link t/profiles/system
  }

  # expect <exit code> <action>: run the checks with t/new as the new system.
  expect() {
    rc=0
    "$checks" "$PWD/t/new" "$2" > out 2>&1 || rc=$?
    if [ "$rc" -ne "$1" ]; then
      echo "FAIL: $name: expected exit $1, got $rc"
      cat out
      exit 1
    fi
    echo "ok: $name"
  }

  contains() {
    if ! grep -qF -- "$1" out; then
      echo "FAIL: $name: output does not contain: $1"
      cat out
      exit 1
    fi
  }

  for action in switch boot test; do
    name="wrong host refuses $action"
    reset node0
    expect 1 "$action"
    contains "The running hostname is:       node0"
    contains "The configuration is for host: $want"
    contains "--hostname node0"
    contains "echo $want | sudo tee t/override"
  done

  for action in switch boot test; do
    name="correct host permits $action"
    reset "$want"
    expect 0 "$action"
  done

  name="installation: no booted-system, action boot"
  reset nixos-installer
  rm t/booted-system
  expect 0 boot

  name="no booted-system does not permit switch"
  reset nixos-installer
  rm t/booted-system
  expect 1 switch

  name="new system is already the current system"
  reset node0
  ln -sfn "$PWD/t/new" t/current-system
  expect 0 boot

  name="override permits one switch"
  reset node0
  echo "$want" > t/override
  expect 0 switch
  [ ! -e t/override ] || { echo "FAIL: override not removed"; exit 1; }
  name="override does not apply a second time"
  expect 1 switch

  name="override for another hostname refuses"
  reset node0
  echo node9 > t/override
  expect 1 boot
  contains "holds \"node9\", not \"$want\""
  [ -e t/override ] || { echo "FAIL: override removed"; exit 1; }

  name="dry-activate does not use up the override"
  reset node0
  echo "$want" > t/override
  expect 0 dry-activate
  [ -e t/override ] || { echo "FAIL: override removed by dry-activate"; exit 1; }

  name="refused boot after nh set the profile"
  reset node0
  ln -s "$PWD/t/new" t/profiles/system-2-link
  ln -sfn system-2-link t/profiles/system
  expect 1 boot
  contains "generation 2"
  contains "sudo nix-env --profile t/profiles/system --rollback"
  contains "sudo nix-env --profile t/profiles/system --delete-generations 2"

  name="refused switch does not mention the profile"
  reset node0
  expect 1 switch
  if grep -qF "system profile" out; then
    echo "FAIL: $name"
    cat out
    exit 1
  fi

  touch $out
''
