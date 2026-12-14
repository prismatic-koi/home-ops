# NixOS node runbook

## Purpose

This runbook covers the NixOS nodes of the k3s cluster. It belongs to step 4
of #3760. It has four procedures:

| Section | Use it when |
|---|---|
| 1a. Routine update | The weekly `update flake.lock` pull request is ready to deploy. |
| 1b. Release bump | NixOS publishes a new release (May and November). |
| 1c. Installation of an agent | You convert an agent host that runs another OS to NixOS. |
| 1d. Installation of a server | You convert a server host (an etcd member) that runs another OS to NixOS. |

node3 has the agent role. node2 is the first host with the server role. The
commands in sections 1a, 1b and 1c use node3 as the example. For another
node, replace `node3`.

Before a node runs NixOS, a merge of a `flake.lock` pull request changes
nothing on the cluster. The operator deploys each change by hand.

## 1a. Routine update

### Read the pull request

The closure diff of each host is the evidence. Release notes are not. The
body of the `update flake.lock` pull request holds the closure diff. If the
body has no diff, build the new closure and compare it with `main`:

```bash
nix build .#nixosConfigurations.node3.config.system.build.toplevel
```

### Decide: reboot or switch

If the closure diff shows a change to any of these, use the reboot path:

- the kernel
- the initrd
- the kernel modules
- systemd
- glibc

Otherwise, use the switch path. The `nh` package diff (`dix`) shows the same
evidence when you deploy.

If you are not sure, use the reboot path.

### Check the k3s version first

Every node gets k3s from the `k3s_1_36` package of nixpkgs, through the
same `flake.lock` update. No other path upgrades k3s on a node. #4408
removed `system-upgrade-controller`.

A kubelet older than the API server is in the supported version skew. A
kubelet newer than the API server is not supported.

If the closure diff shows a k3s change, deploy the update to the servers
(node0, node1, node2) before the agent (node3). The kubelet of an agent can
connect to the API server of any server, so an agent must not run a newer
k3s than a server. To read the k3s version of each node:

```bash
kubectl get nodes -o wide
```

### Before you deploy

1. Merge the pull request. Go to the root of the repository on the operator
   machine, and update it: `git pull`.
2. Use the ssh alias, `ben@node3`. Do not use a raw IP address. The operator
   ssh config sets the identity file for the alias. A raw IP address needs an
   ssh agent that holds the key.

   `nh os switch` and `nh os boot` with `--target-host ben@<LAN address>`
   fail with `Permission denied (publickey)`, because `nh` takes no `-i`.
   Start an ssh agent and add the key, or use the alias:

   ```bash
   eval "$(ssh-agent)"; ssh-add <identity file>
   ```

   The alias must point at the current tailnet address of the node. A
   reinstalled node gets a new tailnet address, and the old alias then fails
   with `No route to host`. Ask the nixos-config coordinator to change the
   alias. Do not edit the ssh config by hand.
3. A node that you install from `main` trusts `ben` from its first boot, so
   `nh` works on its first apply. To read the setting on a node:

   ```bash
   ssh node3 grep trusted-users /etc/nix/nix.conf
   ```

   The line must hold `@wheel`. Do not use `nix config show` on the node. It
   fails, because `nix-command` is not enabled there.

### A NixOS server: one etcd member at a time

node0, node1 and node2 are etcd members, and etcd needs two of the three for
quorum. A reboot of a server stops its etcd member. A switch that changes
k3s (the package or the flags) restarts k3s, and so restarts its etcd
member.

CAUTION: Before you reboot a NixOS server, or switch it to a system with a
k3s change, make sure that no other server restarts. Two servers down at
the same time stop etcd and the API server.

1. Make sure that the other servers are `Ready`, and that etcd has three
   members. Section 1d, "The etcd commands", gives the command that lists the
   members.
2. Before you restart a server, read #4161 and the phase B incident
   comment of #3760. One lesson of #4161: a drain directly after an uncordon
   sent most pods to one node. After you uncordon a node, wait until the pods
   settle. Then drain the next node.

### Routine command

The commands in this section use `node3` as the example. Each command takes
the host name of the node that you update. For a server (node0, node1 or
node2), do "A NixOS server: one etcd member at a time" before the reboot
path.

From the second apply on, use `nh`. It builds on the operator machine and
copies the closure to the node. Before it asks, it shows the `dix` package
diff against the running system.

The user `ben` has sudo with no password. `nh` refuses an empty password
unless the command has `--elevation-strategy=empty-password`.

Switch path:

```bash
nh os switch . --hostname node3 --target-host ben@node3 --elevation-strategy=empty-password --ask
```

Reboot path, step 1: set the new system as the next boot, with no switch:

```bash
nh os boot . --hostname node3 --target-host ben@node3 --elevation-strategy=empty-password --ask
```

### The hostname check

Each node configuration holds a pre-switch check,
`nixos/modules/hostname-guard.nix` (#4428). `switch-to-configuration` runs
the check before the boot loader install and before the activation. The check
compares the running hostname of the host with `networking.hostName` of the
new configuration. If the two names are different, the check stops
`switch-to-configuration`, and `nh` exits with an error.

The check stops a wrong `--hostname` or a wrong `--target-host`. On
2026-12-14, `nh os switch . --hostname node1 --target-host ben@node0`
activated the configuration of node1 on node0. node0 then left the cluster.

The error for that command is:

```
hostname-guard: ERROR: the switch to this configuration is refused.
  The running hostname is:       node0
  The configuration is for host: node1
The switch stopped before the boot loader install and before the activation.

If you selected the wrong configuration, run the same command again with --hostname node0.

If you want to change the hostname of this host to node1, run this command on this host:
  echo node1 | sudo tee /run/nixos-hostname-change
Then run the same command again. The override applies to one switch only. A reboot removes it.
Pre-switch check 'hostnameGuard' failed
```

If you selected the wrong configuration, correct `--hostname` or
`--target-host`. Then run the command again.

#### After a refused `nh os switch`

`nh os switch --target-host` runs `switch-to-configuration switch` before it
sets the system profile. So a refused switch changes nothing on the host:

- The system profile has no new generation.
- The boot menu has no new entry.
- `/run/current-system` does not change.

#### After a refused `nh os boot`

`nh os boot --target-host` sets the system profile before it runs
`switch-to-configuration boot`. The check cannot stop the profile update. So
the result is different:

- The system profile has a new generation, with the configuration of the
  other host. `/nix/var/nix/profiles/system` points to this generation.
- The boot menu has no new entry, because the check stopped the boot loader
  install.
- `/run/current-system` does not change.

The next boot loader install adds the bad generation to the boot menu. It is
not the default entry. The error message gives the number of the generation
and the two commands that remove it. Run the two commands on the host.
Replace `<N>` with the number from the error message:

```bash
ssh node3 'sudo nix-env --profile /nix/var/nix/profiles/system --rollback'
ssh node3 'sudo nix-env --profile /nix/var/nix/profiles/system --delete-generations <N>'
```

`--rollback` points the profile at the previous generation again. Then
`--delete-generations` can delete generation `<N>`, because it is no longer
the current generation.

#### Override for a deliberate hostname change

The override is the file `/run/nixos-hostname-change` on the host. The file
must hold the hostname of the new configuration.

1. Write the new hostname into the file. Replace `<new hostname>`:

   ```bash
   ssh node3 'echo <new hostname> | sudo tee /run/nixos-hostname-change'
   ```

2. Run the `nh` command again.

The override does not stay:

- When the check permits a `switch`, a `boot` or a `test` with the override,
  it deletes the file. So the override applies to one switch only.
- `/run` is a tmpfs, so a reboot deletes the file.
- `dry-activate` does not delete the file.

`nh os switch` runs `switch-to-configuration` two times: `switch`, then
`boot`. The first call deletes the file. The second call does not need it,
because the new configuration is then the current system.

If the switch fails after the check, for example in the boot loader install,
write the file again before you try again.

`NIXOS_NO_CHECK=1` also stops the hostname check, but it stops every other
pre-switch check too. Do not use it for a hostname change.

#### Installation

The check does not apply to an installation. `nixos-anywhere` runs
`nixos-install`, and `nixos-install` runs `switch-to-configuration boot` in a
chroot of the new root. In that chroot, the hostname is the hostname of the
installer, and `/run/booted-system` does not exist. If the action is `boot`
and `/run/booted-system` does not exist, the check passes. Sections 1c and 1d
need no extra step.

### Switch path: check for an outstanding reboot

After a switch, compare the booted system with the current system:

```bash
ssh node3 'readlink /run/booted-system /run/current-system'
```

If the two lines are different, the node needs a reboot to run the new
system. Plan the reboot path.

### Reboot path

CAUTION: Do all of these steps for one node only. Wait until every Longhorn
volume reports `healthy`, then go to the next node. Keep
`concurrent-replica-rebuild-per-node-limit` at `1`. Longhorn replicas stay on
the node during a reboot.

1. Run `nh os boot` (see above). Do not run `nh os switch` on this path.
2. Drain the node:

   ```bash
   kubectl drain node3 --ignore-daemonsets --delete-emptydir-data
   ```

   Make sure that you drain the node that you deploy to. Read the name
   again before you run the command.

   `kubectl drain` cordons the node first. A separate `kubectl cordon` is
   not necessary.

   The drain can pause on the Longhorn instance-manager pod. Each
   instance-manager has a PodDisruptionBudget that allows 0 disruptions while
   the node runs attached engines. With `node-drain-policy` set to
   `block-if-contains-last-replica`, Longhorn releases the budget when the
   node holds no last replica of a volume. Then the drain finishes.

   If the drain does not finish, make sure that every volume is `healthy`,
   with replicas on other nodes. Do not change `node-drain-policy`.

   A pod with a `local-path` volume on the node stays `Pending` from the
   drain until the uncordon. This is expected.
3. Reboot the node:

   ```bash
   ssh node3 sudo systemctl reboot
   ```

4. Wait until `ssh node3` works. Then run the checks:

   ```bash
   ssh node3 'grep VERSION_ID /etc/os-release; uname -r; readlink /run/booted-system /run/current-system; dix --version'
   ```

   The two `readlink` lines must be equal. If they are different, the node
   did not boot the new system. Do not uncordon. Read the boot log.
5. Check the node in the cluster. The node must be `Ready`:

   ```bash
   kubectl get node node3
   ```

   The node is `Ready` about one minute before `cilium`, `cilium-envoy` and
   `alloy` are ready on it. Before the uncordon, make sure that every
   DaemonSet is ready on all nodes. This command must print nothing:

   ```bash
   kubectl get ds -A --no-headers | awk '$3!=$5 || $3!=$7'
   ```

   For a NixOS server, also make sure that etcd has three members, all with
   `learner=false`, and that kube-vip on the server joined the leader
   election. Section 1d gives the checks: "The etcd commands", and the log
   and lease checks of step 16.

6. Uncordon the node:

   ```bash
   kubectl uncordon node3
   ```

7. Make sure that every Longhorn volume reports `healthy`:

   ```bash
   kubectl -n longhorn-system get volumes.longhorn.io
   ```

   After the reboot of a node with replicas, the volumes are `degraded`
   until Longhorn rebuilds the replicas of the node. On 2026-12-11, all 25
   volumes were `degraded` after the reboot of node3. The rebuild took about
   20 minutes. To follow the rebuild, run:

   ```bash
   watch kubectl -n longhorn-system get volumes.longhorn.io
   ```

   Do not drain or reboot another node until all volumes are `healthy`.

### Troubleshooting: the activation fails

If the activation of `nh os switch` fails, for example because the k3s unit
crash-loops, `nh` does not add the failed generation to the system profile.
The profile still points to the previous generation. To activate the previous
generation again, run:

```bash
ssh node3 'sudo /nix/var/nix/profiles/system/bin/switch-to-configuration switch'
```

This rolled node3 back on 2026-12-05, after the k3s agent stopped with
`flag provided but not defined: -disable-kube-proxy`.

### Troubleshooting: `lacks a signature by a trusted key`

If `nh` fails with this error, the running system of the node does not have
`nix.settings.trusted-users = [ "@wheel" ]` (#4335):

```
error: cannot add path '/nix/store/...' because it lacks a signature by a trusted key
```

The cause: `nix copy` sends the closure as `ben`, and the nix daemon on the
node accepts an unsigned closure from a trusted user only.

To recover, build on the node itself. The node builds its own closure from
the repository on GitHub, so no signature is necessary. The change of #4335
must be on `main` first:

```bash
ssh node3 'sudo nixos-rebuild boot --flake github:prismatic-koi/home-ops#node3'
```

Then reboot the node (see "Reboot path"). After the reboot, the node trusts
`@wheel`. Use `nh` again.

This happened once. On 2026-12-05, the first apply to node3 failed, because
node3 was installed before #4335. A node that you install from `main` has the
setting in its first system.

## 1b. Release bump

NixOS publishes a release in May and in November. The previous release has
one month of support after the new release.

`update-flakes` does not move to the next release. It updates `flake.lock`
inside the current branch only. The release bump is a manual pull request.
#4334 plans an automatic `release bump due` issue in update-flakes. That
issue is not done yet. Until it is done, watch the release dates yourself.

To bump the release:

1. In `flake.nix`, change the `nixpkgs` branch to the new release, for
   example `nixos-26.11`.
2. Update `flake.lock`: `nix flake update`.
3. Do not change `system.stateVersion`. It records the release of the first
   install, not the current release. A change can break the state of
   existing data.
4. Build every host and run the flake check:

   ```bash
   nix flake check
   nix build .#nixosConfigurations.node0.config.system.build.toplevel
   nix build .#nixosConfigurations.node1.config.system.build.toplevel
   nix build .#nixosConfigurations.node2.config.system.build.toplevel
   nix build .#nixosConfigurations.node3.config.system.build.toplevel
   ```

5. Check the k3s package. The k3s version in nixpkgs can be one patch behind
   the cluster. This is in the supported version skew.
6. In the pull request, give the closure diff of each host and the decision:
   reboot or switch. A release bump changes the kernel, systemd and glibc. So
   the decision is almost always reboot.
7. Deploy the change with section 1a.

Worked example: #4327 and its pull request #4329 moved the flake from
`nixos-26.05` to `nixos-26.11`. `system.stateVersion` stayed `"26.05"`. The
decision for node3 was reboot, because the kernel build, the initrd, the
kernel modules, systemd and glibc changed.

## 1c. Installation of an agent

This procedure covers the agent role only. For a server host, use section 1d.
Section 1d refers to some parts of this section.

The first conversion was node3 (step 3 of #3760).

### Before you start

- Do the work in `nixos/modules/README.md`: the host age identity, the
  recipient in `.sops.yaml`, and the real k3s join token. That file also
  holds the two-pass installation commands. This runbook gives the order of
  the cluster steps around them.
- The machine file for the host must hold the admin user, the hardware
  configuration, and the boot setting
  `boot.loader.efi.canTouchEfiVariables = true`.
- The installer has no tailscale. The ssh alias for the host points at the
  tailnet address, so it does not work during the installation. Use the LAN
  address of the host in each `nixos-anywhere` command and each `ssh root@`
  command. A raw address gets no identity file from the ssh config. So add
  `-i <identity file>` to each command, or use an ssh agent that holds the key.
  This command shows the identity file of the alias:

  ```bash
  ssh -G <alias> | grep -E '^(hostname|identityfile) '
  ```
- `nixos-anywhere` is not installed on the operator machine. Run it with
  `nix run github:nix-community/nixos-anywhere --`.

### The bandwidth incident of 2026-12-05

CAUTION: A fast Longhorn eviction can stop etcd. On 2026-12-05, the eviction
of node3 started with `concurrent-replica-rebuild-per-node-limit` at `2`.
Every replica had to go to node1, because `replica-soft-anti-affinity` is
`false` and node1 held no replica.

- node1 received 945-963 Mbps on its 1 Gbps link. etcd shares that link.
- The etcd followers logged `waiting for ReadIndex response took too long`.
  k3s restarted on node0, node1 and node2. The API VIP refused connections
  for a short time.
- 6 volumes went `degraded`. Each volume kept at least 2 healthy replicas.
  No data was lost.
- CPU and disk stayed low. The network was the only saturated resource.

Recovery: pause the eviction (`evictionRequested: false`), and set
`concurrent-replica-rebuild-per-node-limit` to `1`. Then node1 received
350-530 Mbps and etcd recovered. After all volumes reported `healthy`, the
eviction ran again with the limit at `1`. It finished with no restart and no
degraded volume.

The v1 data engine has no rebuild bandwidth limit.
`replica-rebuilding-bandwidth-limit` applies to the v2 engine only. So the
rebuild limit of `1` is the only control.

The value comes from the Longhorn HelmRelease, in
`kubernetes/cluster0/apps/longhorn-system/longhorn/app/helm-release.yaml`
(`defaultSettings.concurrentReplicaRebuildPerNodeLimit`). Longhorn applies
`defaultSettings` from its ConfigMap again, so a manual change on the cluster
does not last. On 2026-12-05, the operator set the value to `1` by hand, and
it went back to `2`. The value in Git must be `1`. If it is not, change it in
Git. Do not rely on a manual change.

### Order of the cluster steps (phase B)

The first `nixos-anywhere` step (`--phases kexec`) stops k3s on the node with
no drain. So do these steps first:

1. Make sure that the last Longhorn backup is recent.
2. Make sure that `concurrent-replica-rebuild-per-node-limit` is `1`. Read
   the live value:

   ```bash
   kubectl -n longhorn-system get settings.longhorn.io \
     concurrent-replica-rebuild-per-node-limit
   ```

   The value must be `1`. If it is not, change
   `defaultSettings.concurrentReplicaRebuildPerNodeLimit` in the Longhorn
   HelmRelease and wait for Flux to apply it. A manual change does not last.
3. Measure the link of the node that receives the replicas. Watch `readyz` on
   all three servers during the eviction. At the first failure, pause the
   eviction.
4. Request the eviction of the replicas on the node, and disable scheduling
   on the node in Longhorn. Wait until the node holds 0 replicas and every
   volume reports `healthy`.
5. No step. #4408 removed this step. The step numbers stay, so that the
   references to the later steps stay correct.
6. If the node holds a `local-path` volume, delete it. The format deletes its
   directory. On node3, this was the Prometheus PVC
   `monitoring/prometheus-prometheus-kube-prometheus-db-prometheus-prometheus-kube-prometheus-1`.
   Cordon or drain the node first: the delete waits until the pod releases
   the volume. CAUTION: Run the delete command one time only. A second run
   deletes the new PVC that the StatefulSet creates.
7. Drain the node:

   ```bash
   kubectl drain node3 --ignore-daemonsets --delete-emptydir-data
   ```

   If `headscale-0` runs on the node, it moves. Until it runs again, tailnet
   clients cannot register or re-key.
8. Just before the installation, delete the Node object and the Longhorn
   node:

   ```bash
   kubectl delete node node3
   kubectl -n longhorn-system delete nodes.longhorn.io node3
   ```

### Installation

Run the two-pass installation in `nixos/modules/README.md`. These points
come from the node3 installation:

- CAUTION: Format the root partition only when the node holds 0 Longhorn
  replicas. The format deletes Ubuntu and every replica on the node. If the
  node restarts before the installation ends, it cannot boot from its disk.
- The procedure formats the root partition only (`mkfs.ext4 -L nixos`). It
  does not format the ESP. The ESP keeps the Ubuntu files. With
  `boot.loader.efi.canTouchEfiVariables = true`, systemd-boot is first in the
  boot order. node2 kept its ESP and booted systemd-boot first.
- The node3 installation was a one-off: the operator also formatted the ESP
  (`mkfs.fat -F 32 -n boot`). That removed the Ubuntu GRUB files. No
  boot-entry problem occurred. Do not repeat the ESP format.
- After the first boot, run `sudo bootctl status`. The first entry in the
  list of boot loaders in EFI variables must be `Linux Boot Manager`. If the
  box stops at a GRUB prompt, select the Linux Boot Manager entry in the
  firmware menu.
- If Cilium runs, make sure that its agent log on the node has no
  `iptables match socket is not available`.

### Register the node in headscale

The installation removes the tailscale state of the Ubuntu host. A
reinstalled host registers as a new headscale node, with a new tailnet IP
and a name with a `-1` suffix. Delete the old node and rename the new node.
The procedure is in `docs/runbooks/tailnet-control-plane-access.md`, in the
section "Register a reinstalled host".

### After the installation

1. The new Node object and the new Longhorn node are created schedulable.
   No uncordon step is necessary.
2. Make sure that the node is `Ready` and has the label
   `node.home-ops/os=nixos`:

   ```bash
   kubectl get node node3 --show-labels
   ```

3. Longhorn rebuilds replicas onto the node. The rebuild limit of `1` still
   applies. Keep it at `1` until the migration of #3760 is complete.
4. Make sure that every Longhorn volume reports `healthy`.

### Rollback to Ubuntu

A rollback to Ubuntu repeats the same two hazards: evict the Longhorn
replicas from the node, then remove the stale Longhorn disk record.

## 1d. Installation of a server

A server host is an etcd member. Steps 5 and 6 of #3760 converted node2, node1 and node0 with this
procedure. The commands use node2 as the
host. For node0 or node1, replace `node2` in the commands with the name of
the host, and `10.87.42.102` with the address of the host. Do not change the
loop of step 5. It always lists the three servers.

A server installation has two risks that an agent installation does not have:

- etcd has three members. While the host is out of etcd, etcd has no spare
  member. If one more server stops, the API server stops.
- The installation removes the kube-vip pod of the host. The two other
  servers hold the VIP until the host runs kube-vip again.

### Facts about node2

The operator measured these facts on 2026-12-09. Measure them again before
the installation.

| Item | Value |
|---|---|
| Address | `10.87.42.102`. UniFi gives this fixed address to the MAC address `48:21:0b:25:da:38`. So the installer and NixOS get the same address from DHCP. |
| Interface | `enp88s0`. `nixos/machines/node2.nix` enables DHCP on this interface only. node3 uses `eno1`. The Wi-Fi interface `wlo1` is not in use. |
| Disk | Samsung SSD 980 1TB at `/dev/nvme0n1`. `nvme0n1p1` is the `vfat` ESP (1.1 GB, mounted at `/boot/efi` on Ubuntu). `nvme0n1p2` is the `ext4` root. |
| Machine files | `nixos/machines/node2.nix`, and the hardware file `nixos/machines/node2-hardware.nix`. The hardware file is a placeholder until step 11. |
| Tailnet | `tag:ts-cp`. node2 advertises the route `10.87.42.2/32`. |
| Longhorn | One disk at `/var/lib/longhorn/`. 25 replicas on 2026-12-09. |
| `local-path` volumes | Two on 2026-12-10: the volumes of Prometheus replica 1 and Alertmanager replica 1. Step 8 deletes them. |
| `--server` of node0 and node1 | `https://10.87.42.102:6443`, the address of node2. |

### Facts about node0 and node1

The operator measured these facts on 2026-12-11 (#4396). Measure them again
before each installation.

| Item | node0 | node1 |
|---|---|---|
| Address | `10.87.42.100`. UniFi gives this fixed address to the MAC address `48:21:0b:36:ac:d4`. UniFi shows `10.87.42.2` as the current address of node0, because node0 holds the VIP. | `10.87.42.101`. UniFi gives this fixed address to the MAC address `48:21:0b:2d:b2:fd`. |
| Interface | `enp88s0`. The Wi-Fi interface `wlo1` is down. | `enp88s0`. The Wi-Fi interface `wlo1` is down. |
| Disk | Samsung SSD 980 1TB at `/dev/nvme0n1`. `nvme0n1p1` is the `vfat` ESP (1 GB, mounted at `/boot/efi` on Ubuntu). `nvme0n1p2` is the `ext4` root. | Samsung SSD 980 PRO 1TB at `/dev/nvme0n1`. The same layout as node0. |
| Machine files | `nixos/machines/node0.nix`, and the hardware file `nixos/machines/node0-hardware.nix`. The hardware file is a placeholder until step 11. | `nixos/machines/node1.nix`, and the hardware file `nixos/machines/node1-hardware.nix`. The hardware file is a placeholder until step 11. |
| GPU | Intel, device `9a49`. Jellyfin runs on node0. | Intel, device `9a49`. Plex runs on node1. |
| Tailnet | `tag:ts-cp`. node0 advertises the route `10.87.42.2/32`. headscale ID 11, `100.64.0.10`. | `tag:ts-cp`. node1 advertises the route `10.87.42.2/32`. headscale ID 12, `100.64.0.11`. |
| `local-path` volumes | The volumes of Prometheus replica 0 and Alertmanager replica 0. The fleet-ingest volume became a Longhorn volume on 2026-12-11 (#4389). | The volume of Prometheus replica 1. |
| VIP | node0 holds the VIP. It is the holder of the lease `plndr-cp-lock`. | node1 does not hold the VIP. |
| k3s | `v1.36.7+k3s1` | `v1.36.7+k3s1` |

### Step 6: node1, then node0

Do the procedure below for node1 first. Then do it for node0. Start node0
only when these conditions are true:

- Step 19 of node1 is complete.
- `ssh node1 true` works. The installation changes the tailnet address of
  node1, and step 5 uses the ssh alias (step 18.7).

#4396 sets no soak time between the two installations. But the pods that
the drain of node0 moves must settle before the kexec of node0. See "The
drain of node0" below.

These facts apply to step 6 of #3760:

- The k3s version. After step 6, every server runs the k3s version of
  nixpkgs. On 2026-12-11, `flake.lock` on `main` gave `v1.36.6+k3s1`, and
  node0 and node1 ran `v1.36.7+k3s1`. So the control plane moves back one
  patch release. The release notes of `v1.36.7+k3s1` give no change of the
  etcd data and no change of a storage version. Both releases embed etcd
  `v3.6.14-k3s3`.
- The etcd snapshots. The format deletes the snapshots on the host. Step 1
  gives the snapshot check.
- The VIP. If the host holds the VIP, the kexec moves the VIP to another
  server. On 2026-12-11, node0 held the VIP. So the kexec of node0 moves the
  VIP to node1 or node2. The failover takes about 2 to 15 seconds. The lease
  of kube-vip has a duration of 15 seconds and a retry period of 2 seconds
  (`kubernetes/cluster0/bootstrap/kube-vip/kube-vip.yaml`). If kube-vip on
  the host releases the lease, another server takes the VIP at its next
  retry. The kexec runs `kexec -e` with no clean stop, so kube-vip cannot
  release the lease. So expect the long end: another server takes the VIP
  when the lease expires, about 15 seconds after the last renewal. During
  the failover, a request to `https://10.87.42.2:6443` fails.
- Plex and Jellyfin. Each needs a node with an Intel GPU: the
  `nodeSelector` `intel.feature.node.kubernetes.io/gpu: "true"` and a limit
  of `gpu.intel.com/i915: 1`. All four nodes have an Intel GPU. node0, node1
  and node2 have the device `9a49`, and node3 has the device `9b41`. So the
  drain of node0 or node1 can move Plex or Jellyfin to any other node.
- The Longhorn eviction. `replica-soft-anti-affinity` is `false`, so each
  replica goes to the node that holds no replica of its volume. On
  2026-12-11, node2 held 1 replica, and node0, node1 and node3 held 25 or 26
  each. So node2 receives almost all replicas of node1. If node1 holds no
  replica after its installation, node1 receives the replicas of node0. In
  step 4, substep 1 uses the host, and substep 2 uses the node that receives
  the replicas in place of node3. In step 5, measure the link of the node
  that receives the replicas.
- The drain of node0 (#4161). After its installation, node1 runs few pods.
  The cluster has no descheduler. So the drain of node0 in step 8.4 sends
  most pods of node0 to node1. node1 also holds the replicas of node0 after
  the eviction. On 2026-11-14, a drain directly after an uncordon sent most
  pods to one node. The disk of that node was 90% busy, and the node was
  `NotReady` for about 7 minutes (#4161). In the window of node0, node1 is
  one of the two etcd members, and etcd needs both. So step 8.7 makes sure
  that the pods settle before the kexec.
- The `local-path` volumes. In steps 8.3 and 8.5, use the volumes and the
  pods that the list of step 8.1 shows on the host. The operator accepts the
  loss of Prometheus history (#4396):
  - The installation of node1 deletes the volume of Prometheus replica 1.
    Replica 1 then starts with no data. Replica 0 on node0 keeps 7 days.
  - The installation of node0 deletes the volumes of Prometheus replica 0
    and Alertmanager replica 0. After that, Prometheus holds only the data
    that replica 1 collected after the installation of node1. Alertmanager
    replica 1 runs on node3 and keeps its data.
- The fleet-ingest volume. The PVC
  `prometheus-fleet-ingest-db-prometheus-fleet-ingest-0` became a Longhorn
  volume on 2026-12-11 (#4389). Before the kexec of node0, step 8.6
  makes sure of this again.

### Before you start

- Do steps 1 to 7 of "Installation procedure for a new host" in
  `nixos/modules/README.md`. The recipients of node0, node1 and node2 are
  already in the `nixos/` rule of `.sops.yaml` (#4367, #4396). Run
  `sops updatekeys` on every sops file under `nixos/`, and merge the change.
  Then make sure that each file holds the recipient of the host (step 5 of
  that procedure).
- Read "The bandwidth incident of 2026-12-05" in section 1c.
- Compare the k3s versions with `kubectl get nodes -o wide`. All servers must
  have the same minor version. The host gets k3s from nixpkgs, and it can be
  one patch release behind another server.
- Use the operator machine on the LAN. The installer has no tailscale.
- Make sure that the host has no hand-applied label that a pod needs. The
  delete of the Node object in step 10 removes every hand-applied label.
  List the labels that only the host has:

  ```bash
  kubectl get nodes -o json | jq -r --arg n <host> '[.items[]|{n:.metadata.name,l:(.metadata.labels|keys)}] as $a | ($a[]|select(.n==$n).l) - ([$a[]|select(.n!=$n).l[]]|unique) | .[]'
  ```

  Then list every pod whose node affinity or node selector matches only the
  host. A USB device in the host is a cause. On 2026-12-12, the ConBee II
  USB stick was in node0, and the pod `zigbee2mqtt` required the label
  `app=zigbee-controller`, which the operator had applied to node0 by hand.
  The drain left the pod `Pending` (#4406). If a pod needs such a label,
  change the pod to select a label that the cluster sets, for example the
  NFD USB label, before you start.
- Make sure that Secure Boot is off on the host. The installer kernel and
  systemd-boot are not signed. With Secure Boot on, the kexec fails with
  `kexec_file: Enforced kernel signature verification failed (-61)`. Run:

  ```bash
  ssh <host> mokutil --sb-state
  ```

  The output must be `SecureBoot disabled`. If it is not, turn Secure Boot
  off in the firmware. This change needs physical access. The power-off of
  a server for the firmware starts the window (one etcd member down), so
  read "The window with two etcd members" first.

### The window with two etcd members

The window starts at step 9 (the kexec). It ends at step 14, when etcd has
three members again.

CAUTION: In the window, do not restart k3s on the two other servers, and do
not reboot them. etcd has two running members, and it needs both for quorum.
If one stops, the API server stops until it runs again. On a NixOS server, a
switch with a k3s change also restarts k3s.

If one of the two other servers restarts in the window, k3s starts again from
its etcd data. It does not need its `--server` address (#4367). The API
server comes back when both servers run.

### The etcd commands

To list the etcd members, run this command:

```bash
ssh node0 curl -sk https://127.0.0.1:6443/db/info \
  | jq -r '.members[] | "\(.name) \(.peerURLs[0]) learner=\(.isLearner // false)"'
```

k3s answers `/db/info` only for a request from the same host or with a
server credential. So the command runs `curl` on node0 through `ssh`. You can
use any server that is not the host in place of node0. For the installation
of node0, use node2. Run the member list on a server other than the host
under conversion. The host stops k3s at the kexec.

To remove the etcd member of node2, delete its Node object:

```bash
kubectl delete node node2
```

When you delete the Node object of an etcd server, k3s removes the etcd member
of that server. The command returns after the removal.

CAUTION: Read the node name again before you run the delete command. A delete
of another server removes a member that runs.

### Procedure

1. Make sure that a scheduled etcd snapshot on another server is less than
   12 hours old. Read only the snapshots of the servers that stay. The format deletes the snapshots of the
   host.

   ```bash
   kubectl get etcdsnapshotfiles.k3s.cattle.io --sort-by=.status.creationTime
   ```

   Read the last lines. A scheduled snapshot has the name
   `etcd-snapshot-<node>-<timestamp>`. The newest snapshot of the other
   server must have a `CREATIONTIME` of less than `12h`. If it does not,
   stop, and find the cause.

   k3s takes a scheduled snapshot on each server every 12 hours. It keeps the
   snapshot on the disk of that server. The format of the host deletes the
   snapshots of the host. k3s keeps the 5 newest scheduled snapshots of
   each server, about 60 hours.
2. Make sure that the last Longhorn backup is recent.
3. Make sure that `concurrent-replica-rebuild-per-node-limit` is `1`. Use
   step 2 of "Order of the cluster steps (phase B)" in section 1c. Keep the
   limit at `1` until the migration of #3760 is complete. On 2026-12-05, a
   limit of `2` filled the link of the node that received the replicas. etcd
   became slow, and k3s restarted on all three servers. See "The bandwidth
   incident of 2026-12-05" in section 1c.
4. Make sure that node3 has enough free space for the real data of every
   replica on node2. `replica-soft-anti-affinity` is `false`. So each replica
   goes to the node that holds no replica of its volume. On 2026-12-10, that
   node was node3 for all 25 replicas.
   1. Get the real data of the volumes that have a replica on node2, in GiB:

      ```bash
      kubectl -n longhorn-system get replicas.longhorn.io,volumes.longhorn.io -o json \
        | jq '[.items[] | select(.kind == "Replica" and .spec.nodeID == "node2")
               | .spec.volumeName] as $v
              | [.items[] | select(.kind == "Volume" and (.metadata.name | IN($v[])))
                 | .status.actualSize] | add / 1073741824 | floor'
      ```

   2. Get the free space of node3 in GiB, after the reserve of
      `storage-minimal-available-percentage`:

      ```bash
      pct=$(kubectl -n longhorn-system get settings.longhorn.io \
        storage-minimal-available-percentage -o jsonpath='{.value}')
      kubectl -n longhorn-system get nodes.longhorn.io node3 -o json \
        | jq --argjson pct "$pct" '[.status.diskStatus[]
            | .storageAvailable - .storageMaximum * $pct / 100]
            | add / 1073741824 | floor'
      ```

   3. The second number must be more than the first number. If it is not,
      stop. On 2026-12-10, the real data was 303 GiB, and node3 had about
      359 GiB free after the reserve.
5. Measure the link of node3. During the eviction, watch `readyz` on the three
   servers:

   ```bash
   for n in node0 node1 node2; do
     printf '%s ' "$n"; ssh "$n" sudo k3s kubectl get --raw /readyz; echo
   done
   ```

   Each line must end with `ok`. At the first failure, pause the eviction
   (`evictionRequested: false`).
6. Request the eviction of the replicas on node2, and disable scheduling on
   node2 in Longhorn. Wait until node2 holds 0 replicas and every volume
   reports `healthy`. Keep `concurrent-replica-rebuild-per-node-limit` at `1`
   during the eviction (step 3, and "The bandwidth incident of 2026-12-05" in
   section 1c). The rebuilds run one at a time, so expect hours.
7. No step. #4408 removed this step. The step numbers stay, so that the
   references to the later steps stay correct.

8. Delete the `local-path` volumes on node2, and drain node2. The format
   deletes the directory of a `local-path` volume, and a pod with such a
   volume cannot start on another node. This step uses the procedure of step
   6 of phase B in section 1c.
   1. List the `local-path` volumes and the node of each volume:

      ```bash
      kubectl get pv -o json | jq -r '.items[]
        | select(.spec.storageClassName == "local-path")
        | [.spec.claimRef.namespace + "/" + .spec.claimRef.name,
           (.spec.nodeAffinity.required.nodeSelectorTerms[].matchExpressions[].values | join(","))]
        | @tsv'
      ```

      On 2026-12-10, two volumes were on node2:

      - `monitoring/prometheus-prometheus-kube-prometheus-db-prometheus-prometheus-kube-prometheus-1`
      - `monitoring/alertmanager-prometheus-kube-prometheus-db-alertmanager-prometheus-kube-prometheus-1`

      The `-0` replicas of Prometheus and Alertmanager run on node0 and keep
      their data. The delete removes only the data of the `-1` replicas.

   2. Cordon node2:

      ```bash
      kubectl cordon node2
      ```

      Then read the CNPG primaries. The PodDisruptionBudgets `*-primary`
      allow 0 disruptions, so a primary on the host blocks the drain. After
      the cordon, CNPG switches each primary to a replica on another node.
      This takes about one minute:

      ```bash
      kubectl get pods -n databases -l cnpg.io/instanceRole=primary -o wide
      ```

      No primary must run on node2. If one does, wait, and run the command
      again. Do not drain before then.

   3. Delete each PVC that the list shows on node2. CAUTION: Run each delete
      command one time only. A second run deletes the new PVC that the
      StatefulSet creates.

      ```bash
      kubectl -n monitoring delete pvc --wait=false \
        prometheus-prometheus-kube-prometheus-db-prometheus-prometheus-kube-prometheus-1
      kubectl -n monitoring delete pvc --wait=false \
        alertmanager-prometheus-kube-prometheus-db-alertmanager-prometheus-kube-prometheus-1
      ```

      Each PVC stays `Terminating` until the drain stops its pod. The PV has
      the reclaim policy `Delete`, so Kubernetes deletes it with the PVC.
   4. When no CNPG primary runs on node2, drain node2:

      ```bash
      kubectl drain node2 --ignore-daemonsets --delete-emptydir-data
      ```

   5. Make sure that the StatefulSets made new PVCs, and that the `-1` pods
      run on another node:

      ```bash
      kubectl -n monitoring get pvc
      kubectl -n monitoring get pods -o wide \
        prometheus-prometheus-kube-prometheus-1 alertmanager-prometheus-kube-prometheus-1
      ```

      Each new PVC must be `Bound`. Each pod must be `Running` on a node that
      is not node2. Run the command of substep 1 again: it must show no
      volume on node2.
   6. If the host is node0, make sure that the fleet-ingest PVC is a
      Longhorn volume. These commands must print
      `longhorn driver.longhorn.io`:

      ```bash
      pv=$(kubectl -n monitoring get pvc \
        prometheus-fleet-ingest-db-prometheus-fleet-ingest-0 \
        -o jsonpath='{.spec.volumeName}')
      kubectl get pv "$pv" \
        -o jsonpath='{.spec.storageClassName} {.spec.csi.driver}{"\n"}'
      ```

      CAUTION: If the commands print another value or fail, stop. Do not do
      the kexec of step 9. A `local-path` volume of this PVC on node0 holds
      up to 90 days of fleet data, and the format deletes it.
   7. Wait until the pods that the drain moved settle (#4161). Do these
      three checks:
      1. This command must print `No resources found`. A pod that waits for
         a node, a volume or an image has the phase `Pending`.

         ```bash
         kubectl get pods -A --field-selector=status.phase=Pending
         ```

      2. Every node must be `Ready`: `kubectl get nodes`.
      3. Run the `readyz` loop of step 5. Each line must end with `ok`.

      If a check fails, wait one minute, and do the three checks again. If
      the checks do not pass in 15 minutes, stop, and find the cause.

      CAUTION: Do not do the kexec of step 9 before the three checks pass.
      After the kexec, etcd needs both other servers. If one of them stops
      under the load of the moved pods, the API server stops.
9. Boot the installer. This step starts the window.

   Before the kexec, do the snapshot check of step 1 again. The eviction can
   take more than 12 hours. Then use step 1 of "Two-pass remote installation
   of node3" in `nixos/modules/README.md`, with node2 and its address:

   ```bash
   nixos-anywhere --phases kexec --flake .#node2 <user>@10.87.42.102
   ```

   Use the LAN address, and add `-i <identity file>` if no ssh agent holds
   the key. Without the key, the command loops in `ssh-copy-id` with
   `Permission denied (publickey)`. This command shows the identity file of
   the alias: `ssh -G node2 | grep -E '^(hostname|identityfile) '`.

   k3s, etcd and kube-vip stop on node2. If node2 held the VIP, the VIP moves
   to another server after about 2 to 15 seconds. On 2026-12-11, node0 held
   the VIP (see "Step 6: node1, then node0"). The VIP move is expected. On
   2026-12-12, node2 took the VIP within the lease timings when node0 shut
   down.

   After the kexec, node2 does not answer ping, and the ssh alias `node2`
   hangs. This is correct: the alias uses the tailnet address, and the
   installer has no tailscale. Two checks prove that the installer runs:
   1. UniFi shows the MAC address of node2 with the hostname `nixos-installer`.
   2. This command prints `nixos-installer`:

      ```bash
      ssh -i <identity file> root@10.87.42.102 hostname
      ```
10. Remove the etcd member of node2. Use the commands in "The etcd commands":
    1. List the etcd members. The list must hold three members. The member
       of node2 has the peer URL `https://10.87.42.102:2380`.
    2. Delete the Node object: `kubectl delete node node2`.
    3. List the etcd members again. The list must hold two members: the two
       other servers. If the member of node2 is still in the list, stop. Do
       not format the disk.
    4. Delete the Longhorn node:

       ```bash
       kubectl -n longhorn-system delete nodes.longhorn.io node2
       ```

    Do this step after the kexec, not before it. If k3s runs on the host when
    you remove its member, etcd on the host writes a tombstone file. k3s then
    tries to join again through its `--server` address.
11. Format the disk, and get the hardware configuration. Use steps 2 and 3 of
    "Two-pass remote installation of node3" in `nixos/modules/README.md`, with
    node2 and its address:
    1. Make sure that node2 holds 0 Longhorn replicas. This command must print
       `0`:

       ```bash
       kubectl -n longhorn-system get replicas.longhorn.io \
         -l longhornnode=node2 --no-headers | wc -l
       ```

    2. Log in to the installer: `ssh -i <identity file> root@10.87.42.102`.
    3. Run `lsblk -f /dev/nvme0n1`. Make sure that the disk has the layout in
       "Facts about node2" or "Facts about node0 and node1": `nvme0n1p1` is
       the `vfat` ESP, and `nvme0n1p2` is the `ext4` root. If the layout is
       different, stop. Do not format.
    4. Format and mount the root partition. Use README steps 2.4 and 2.5.
    5. Get the hardware configuration. Use README step 3.
    6. Replace the whole placeholder file `nixos/machines/node2-hardware.nix`
       with the output. Commit the file in a pull request. Merge the pull
       request before step 12.
12. Install NixOS and restart node2. Before the install, make sure of three
    facts: the pull request of step 11 is merged, the checkout is on the
    updated `main`, and the placeholder is gone:

    ```bash
    git switch main && git pull
    grep -c CAUTION nixos/machines/node2-hardware.nix
    ```

    The `grep` command must print `0`. On 2026-12-11, node1 booted from `main`
    with the placeholder hardware file, because the hardware pull request was
    not merged. Then use README steps 4 and 5, with
    `--flake .#node2 root@10.87.42.102`. Add `-i <identity file>` to the
    `nixos-anywhere` command if no ssh agent holds the key.
13. After the first boot, do these steps from the LAN:
    1. Remove the old host key: `ssh-keygen -R 10.87.42.102`.
    2. Log in as `ben`: `ssh ben@10.87.42.102`.
       Make sure that the running system is the system that `main`
       evaluates. These two outputs must be equal:

       ```bash
       ssh ben@10.87.42.102 readlink /run/current-system
       nix eval --raw .#nixosConfigurations.node2.config.system.build.toplevel.outPath
       ```

       Run the second command on the operator machine, on `main`.
       Check the mounts with `sudo`, because `/boot` has `dmask=0077`:
       `ssh ben@10.87.42.102 sudo findmnt /boot /`. Before the first
       access, `/boot` can show as `autofs` (systemd GPT auto-mount).
    3. Make sure that systemd-boot is first in the firmware boot order. Run
       `sudo bootctl status`. The first entry in the list of boot loaders in
       EFI variables must be `Linux Boot Manager`. node2 has no `efibootmgr`.
    4. Optional: remove the Ubuntu boot leftovers from the ESP. The
       installation keeps the ESP, so the ESP still holds the Ubuntu boot
       loader, and the firmware still has an `Ubuntu` boot entry. The
       leftovers do not stop a boot. If the `Linux Boot Manager` entry is
       lost, the firmware can start the `Ubuntu` entry. GRUB then looks for
       the old root filesystem and stops at the `grub rescue>` prompt.
       Replace `<host>` with the name of the node. node2 has no
       `efibootmgr`, and `nix-command` is not enabled on it, so the commands
       get `efibootmgr` from nixpkgs.
       1. List the boot entries. Read the number of the `Ubuntu` entry from
          the list. Do not use a fixed number. The number is `0000` on node2.
          ```bash
          ssh <host> "sudo nix --extra-experimental-features 'nix-command flakes' shell nixpkgs#efibootmgr -c efibootmgr"
          ```
       2. Delete the `Ubuntu` entry. Replace `0000` with the number from the
          list.
          ```bash
          ssh <host> "sudo nix --extra-experimental-features 'nix-command flakes' shell nixpkgs#efibootmgr -c efibootmgr -b 0000 -B"
          ```
       3. Remove the Ubuntu files.
          ```bash
          ssh <host> 'sudo rm -r /boot/EFI/ubuntu /boot/EFI/BOOT/fbx64.efi /boot/EFI/BOOT/mmx64.efi'
          ```
       4. Check the result.
          ```bash
          ssh <host> 'sudo find /boot/EFI -maxdepth 2; sudo bootctl status 2>/dev/null | grep -E "Title|File"'
          ```
       Do not remove `/boot/EFI/BOOT/BOOTX64.EFI`. It is systemd-boot after
       the installation. Do not remove the PXE entries of the firmware. On
       node2, they are `Boot0003` and `Boot0004`.
       The expected result: `Linux Boot Manager` is first in `BootOrder`,
       and `/boot/EFI` holds no `ubuntu` folder. A restart is not necessary.
14. Make sure that etcd has three members again. k3s on node2 joins through
    the VIP. k3s adds the new member as a learner, and promotes it when the
    member has the data. List the etcd members. The list must hold three
    members, and each member must show `learner=false`. This step ends the
    window.
15. Make sure that node2 is `Ready` and has the label
    `node.home-ops/os=nixos`:

    ```bash
    kubectl get node node2 --show-labels
    ```

16. Make sure that kube-vip runs on node2, and that the VIP answers:

    ```bash
    kubectl -n kube-system get pod kube-vip-node2 -o wide
    curl -k https://10.87.42.2:6443/livez
    ```

    The pod `kube-vip-node2` must be `Running`. `curl` must print a response.
    k3s turns off anonymous access to the API server, so the response is a
    JSON `Status` with `"code": 401`. This response is correct: an API server
    answers at the VIP. If `curl` prints `Connection refused` or stops with a
    timeout, no server holds the VIP.

    For a check with credentials, run
    `kubectl --server https://10.87.42.2:6443 get --raw /livez`. It must print
    `ok`.

    These two checks do not prove that kube-vip on node2 works. Another
    server can hold the VIP, and the pod stays `Running` when kube-vip
    cannot reach the API server. So make sure that kube-vip on node2 is in
    the leader election:

    ```bash
    kubectl -n kube-system logs kube-vip-node2 \
      | grep -E 'cluster membership|New leader|Error retrieving lease lock'
    ```

    - The output must hold a `cluster membership` line with
      `lock=plndr-cp-lock` and `id=node2`.
    - The output must hold a `New leader` line with `leader=` and the name of
      a server. kube-vip writes this line when it reads the lease, also when
      another server holds the lease.
    - The newest lines must not be `Error retrieving lease lock` lines. If
      these lines repeat up to the time of the check, kube-vip cannot reach
      the API server.

    Then read the holder of the lease. It must be node0, node1 or node2:

    ```bash
    kubectl -n kube-system get lease plndr-cp-lock \
      -o jsonpath='{.spec.holderIdentity}{"\n"}'
    ```

    CAUTION: Do not start the conversion of the next server before this check
    passes. If kube-vip fails on every converted server, the VIP stops at the
    kexec of the last server that is not converted, and Cilium loses the API
    server.
17. Make sure that the cilium-agent log on node2 has no
    `iptables match socket is not available`.
18. Register node2 in headscale. The installation removed the tailscale state
    of node2. Run each `headscale` command in the headscale pod, as in
    `docs/runbooks/tailnet-control-plane-access.md`:
    1. Mint a single-use preauth key with the tag `tag:ts-cp`. Do not add
       `--reusable`. The key auto-approves the VIP route, so keep it out of
       chats and logs. The tag belongs to the
       headscale user `homeops`. `<user-id>` is the numeric ID of `homeops`
       from `headscale users list` (ID 2 on 2026-12-11):

       ```bash
       kubectl -n networking exec statefulset/headscale -- \
         headscale preauthkeys create --user <user-id> --tags tag:ts-cp
       ```

    2. On node2, run `tailscale up` with the flags for node0, node1 and node2:

       ```bash
       sudo tailscale up \
         --login-server=https://hs.${SECRET_PUBLIC_DOMAIN} \
         --authkey=<key-from-the-command-above> \
         --advertise-routes=10.87.42.2/32 \
         --accept-dns=false
       ```

       Do not add `--advertise-tags`. The tag comes from the preauth key.
       `tailscale up` on a server prints `Warning: UDP GRO forwarding is
       suboptimally configured on enp88s0`. This warning is expected (#4398).

       After `tailscale up`, expire the key:

       ```bash
       kubectl -n networking exec statefulset/headscale -- \
         headscale preauthkeys expire --user <user-id> <key>
       ```
    3. Read the node list. Note the ID of the old node2 and the ID of the
       new node, which has the name `node2-1`:

       ```bash
       kubectl -n networking exec statefulset/headscale -- headscale nodes list
       ```

    4. CAUTION: Delete the old node, not the new node. Read the IDs again.
       Then delete the old node:

       ```bash
       kubectl -n networking exec statefulset/headscale -- \
         headscale nodes delete --identifier <old-id> --force
       ```

    5. Rename the new node to `node2`:

       ```bash
       kubectl -n networking exec statefulset/headscale -- \
         headscale nodes rename --identifier <new-id> node2
       ```

    6. Do the checks in "How to verify" of the tailnet runbook. In
       `headscale nodes list`, node2 must show `tag:ts-cp`. This command must
       print `false`:

       ```bash
       ssh ben@10.87.42.102 sudo tailscale debug prefs | jq .CorpDNS
       ```

       headscale approves the route `10.87.42.2/32` automatically.
    7. The tailnet IP of a reinstalled node changes. On 2026-12-11, node2
       changed from `100.64.0.12` to `100.64.0.13`. The old ssh alias then
       fails with `No route to host`. Do not edit the ssh config by hand.
       Ask the nixos-config coordinator to change the ssh alias of node2.
       headscale can give a new node the old address of another node. On
       2026-12-11, node1 got `100.64.0.12`, the old address of node2. The
       alias change must name the new address that you read from
       `headscale nodes list`.
19. Make sure that every Longhorn volume reports `healthy`:

    ```bash
    kubectl -n longhorn-system get volumes.longhorn.io
    ```

    If Longhorn rebuilds replicas onto node2, the rebuild limit of `1` still
    applies.

### If the installation fails in the window

The cluster runs on the two other servers. The window rules stay in effect
until etcd has three members again. Correct the fault, and do the remaining
steps again from the step that failed.
