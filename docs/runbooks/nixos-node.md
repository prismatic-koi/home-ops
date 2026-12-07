# NixOS node runbook

## Purpose

This runbook covers the NixOS nodes of the k3s cluster. It belongs to step 4
of #3760. It has three procedures:

| Section | Use it when |
|---|---|
| 1a. Routine update | The weekly `update flake.lock` pull request is ready to deploy. |
| 1b. Release bump | NixOS publishes a new release (May and November). |
| 1c. Installation | You convert a new Ubuntu host to NixOS. |

Today node3 is the only NixOS node. It has the agent role. The commands use
node3 as the example. For another node, replace `node3`.

Before a node runs NixOS, a merge of a `flake.lock` pull request changes
nothing on the cluster. The operator deploys each change by hand.

## The binary cache prompt

`flake.nix` sets `nixConfig` for the public binary cache
`prismatic-koi-home-ops` (#4331). CI fills the cache.

If `accept-flake-config` is not `true` on the operator machine, each command
that reads the flake stops at a prompt on a terminal. This includes `nh`,
`nix build`, `nix flake check` and `nixos-anywhere --flake`. Nix asks two
questions for `extra-substituters`, then the same two questions for
`extra-trusted-public-keys`:

```
do you want to allow configuration setting 'extra-substituters' to be set to 'https://prismatic-koi-home-ops.cachix.org' (y/N)?
do you want to permanently mark this value as trusted (y/N)?
```

Note: The progress line of `nh` can hide the prompt. If a command stops with
no new output, it waits for an answer.

To use the cache, do one of these steps:

- Answer `y` to each of the four questions. Nix records the two answers in
  `~/.local/share/nix/trusted-settings.json`, and it does not ask again.
- Add `--accept-flake-config` to the `nh` or `nix` command. Nix then does not
  ask.

CAUTION: Do not answer `n` and then `y`. Nix then marks the value as
untrusted permanently, and no later command uses the cache. To undo this,
remove the entry from `~/.local/share/nix/trusted-settings.json`.

If you answer `n` to each question, the command continues without the
cache. Without a terminal, for example in CI, Nix does not ask. It logs
`ignoring untrusted flake configuration setting` and continues.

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

While the cluster is mixed, the k3s versions differ. Renovate and
`system-upgrade-controller` upgrade the Ubuntu servers. The NixOS nodes get
k3s from the `k3s_1_36` package of nixpkgs. On 2026-12-05, node0, node1 and
node2 ran `v1.36.7+k3s1`, and node3 ran `v1.36.6+k3s1`, because nixpkgs had
not packaged 1.36.7.

A kubelet older than the API server is in the supported version skew. A
kubelet newer than the API server is not supported.

If the closure diff shows a k3s change that raises the k3s version of a NixOS
node, do this check before you deploy:

```bash
kubectl get nodes -o wide
```

Every server must already run the new k3s version or a later one. If a
server runs an older version, merge and roll out the Renovate k3s pull
request for the servers first. Then deploy the `flake.lock` update.

This rule ends when step 6 of #3760 converts the servers. After that, no
Ubuntu server upgrades k3s on its own.

### Before you deploy

1. Merge the pull request. Go to the root of the repository on the operator
   machine, and update it: `git pull`.
2. Use the ssh alias, `ben@node3`. Do not use a raw IP address. The operator
   ssh config sets the identity file for the alias. A raw IP address needs an
   ssh agent that holds the key.
3. A node that you install from `main` trusts `ben` from its first boot, so
   `nh` works on its first apply. To read the setting on a node:

   ```bash
   ssh node3 grep trusted-users /etc/nix/nix.conf
   ```

   The line must hold `@wheel`. Do not use `nix config show` on the node. It
   fails, because `nix-command` is not enabled there.
4. If `nh` stops with no new output, it waits for an answer. See "The binary
   cache prompt" above.

### Routine command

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

6. Uncordon the node:

   ```bash
   kubectl uncordon node3
   ```

7. Make sure that every Longhorn volume reports `healthy`:

   ```bash
   kubectl -n longhorn-system get volumes.longhorn.io
   ```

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

## 1c. Installation of a new node

This procedure covers the agent role only. Step 5 and step 6 of #3760 convert
the etcd members. Step 5 adds the server role to this procedure. Do not use
this procedure on a server host.

The first conversion was node3 (step 3 of #3760).

### Before you start

- Do the work in `nixos/modules/README.md`: the host age identity, the
  recipient in `.sops.yaml`, and the real k3s join token. That file also
  holds the two-pass installation commands. This runbook gives the order of
  the cluster steps around them.
- The machine file for the host must hold the admin user, the hardware
  configuration, and the boot setting
  `boot.loader.efi.canTouchEfiVariables = true`.
- The installer has no tailscale. Use the LAN address of the host and pass
  the key with `-i`. The ssh alias for the host points at the tailnet address,
  so it does not work during the installation.
- `nixos-anywhere` is not installed on the operator machine. Run it with
  `nix run github:nix-community/nixos-anywhere --`.
- `nixos-anywhere --flake` can stop at the binary cache prompt. See "The
  binary cache prompt" near the start of this runbook.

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
5. Add the label `node.home-ops/os=nixos` to the node:

   ```bash
   kubectl label node node3 node.home-ops/os=nixos
   ```

   This keeps the `system-upgrade-controller` plans off the node.
   `k3s-node.nix` sets the label again when the node registers.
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
- The installation formatted both partitions: the root partition
  (`mkfs.ext4 -L nixos`) and the ESP (`mkfs.fat -F 32 -n boot`). The ESP
  format removed the Ubuntu GRUB files. No boot-entry problem occurred.
- After the first boot, make sure that `efibootmgr` shows the systemd-boot
  entry first. If the box stops at a GRUB prompt, select the Linux Boot
  Manager entry in the firmware menu.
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
