# NixOS modules

The machine files in `nixos/machines/` import the modules in this directory.

For the routine update, the release bump and the order of the cluster steps
around an installation, see `docs/runbooks/nixos-node.md`.

| Module | Content | Options |
|---|---|---|
| `base-node.nix` | The settings that every node needs, whatever its role or its hardware: the admin user `ben` with the ssh key of `https://github.com/prismatic-koi.keys`, sudo with no password for `wheel`, `wheel` as a trusted nix user (so that `nh os switch --target-host` and `nh os boot --target-host` can copy an unsigned closure), ssh with no password login, the operator tools (`neovim`, `htop`, `net-tools`, `intel-gpu-tools`), `dix` (for the `nh` package diff on the target host), the `tcp_bbr` kernel module, and the weekly timer `k3s-image-prune` (`k3s crictl rmi --prune`). It imports `hostname-guard.nix`. | None. |
| `hostname-guard.nix` | A pre-switch check (`system.preSwitchChecks`). It stops `switch-to-configuration` when the running hostname of the host is different from `networking.hostName` of the new configuration. `docs/runbooks/nixos-node.md`, section 1a, "The hostname check", gives the error, the override and the installation case. `nix flake check` runs the test `nixos/tests/hostname-guard.nix`. | None. |
| `k3s-node.nix` | The `services.k3s` configuration, the `k3s-token` sops-nix secret, the host settings that Cilium needs, the time zone (`Pacific/Auckland`), and `fs.inotify.max_queued_events`. The server role also adds the kube-vip static pod. | `homeOps.k3sNode.role`: `agent` (node3) or `server` (node0, node1, node2). `homeOps.k3sNode.nodeIP`: the value of `--node-ip`. |
| `longhorn-node.nix` | The host prerequisites of Longhorn: `services.openiscsi`, the `iscsi_tcp` and `dm_crypt` kernel modules, NFS support, the host packages that Longhorn looks for, and the `/usr/local/bin` symlink. | `homeOps.longhornNode.initiatorName`: the iSCSI initiator name. Each host must have a different name. |

## The server role

node0, node1 and node2 have the server role (`nixos/machines/node0.nix`,
`node1.nix` and `node2.nix`). `docs/runbooks/nixos-node.md`, section 1d, has
the installation procedure for a server.

Every server joins the existing cluster through the VIP. Both roles set
`services.k3s.serverAddr` to `https://10.87.42.2:6443`. No host sets
`services.k3s.clusterInit`, because that option starts a new etcd cluster. An
assertion in `k3s-node.nix` stops the build if a host sets it.

A server with etcd data does not need its `--server` address to start. k3s
then starts etcd from the data on disk. If the address does not answer, k3s
reconciles its bootstrap data from the local datastore (#4367).

`nix flake check` builds node0, node1, node2 and node3, so CI builds both
roles of `k3s-node.nix`.

### The kube-vip static pod

kube-vip holds the control-plane VIP `10.87.42.2`. On each server, the kubelet
runs kube-vip as a static pod from
`/var/lib/rancher/k3s/agent/pod-manifests/kube-vip.yaml`.

- On a NixOS server, a systemd-tmpfiles rule of the server role links that
  path to `kubernetes/cluster0/bootstrap/kube-vip/kube-vip.yaml` in the nix
  store. The repository holds one copy of the manifest.
- The agent role writes no kube-vip manifest.
- The kubelet follows the link. It reads the directory again at each change
  in the directory, and every 20 seconds.
- A NixOS switch with a changed manifest replaces the link. The kubelet then
  stops the old pod and starts the changed pod. If the server holds the VIP,
  the VIP moves to another server.
- The Nix workflow (`.github/workflows/nix.yaml`) also runs on a change to the
  manifest, because the build of each server reads it.

CAUTION: Do not run two kube-vip processes on one node. The lease identity is
the node name, so both processes act as the holder, and both announce the VIP.

## The k3s join token

`nixos/secrets/k3s.sops.yaml` holds one key, `k3s-token`. `k3s-node.nix`
declares it as a sops-nix secret. `services.k3s.tokenFile` points at the path
of the secret, `/run/secrets/k3s-token`.

The value in the file is the real k3s join token of the cluster. The file
holds it encrypted: the value is an `ENC[...]` string, and sops decrypts it
on the host at activation. #4322 replaced the earlier placeholder. Replace the
token again only when the cluster token changes.

### Replace the token

CAUTION: Do not write the token to a file in the repository. Do not put the
token on a command line. This repository is public.

You need an age identity that can decrypt the file, for example the operator
key `ben-pq`.

1. Go to the root of the repository on the operator machine.
2. Run this command. Replace `<server>` with node0, node1 or node2:

   ```bash
   ssh <server> sudo cat /var/lib/rancher/k3s/server/token \
     | jq -R . \
     | sops set --value-stdin nixos/secrets/k3s.sops.yaml '["k3s-token"]'
   ```

   `sops set` reads a JSON value from stdin. `jq -R .` makes the token into a
   JSON string and removes the newline at its end.
3. If `sudo` on the server asks for a password, the command in step 2 fails.
   Then do these steps:
   1. Run `sops edit nixos/secrets/k3s.sops.yaml`.
   2. In the editor, put the token in place of the placeholder. Save the file.
4. Run `git diff nixos/secrets/k3s.sops.yaml`. Make sure that the diff shows
   only `ENC[...]` values and `sops` metadata.

## Secrets and the host-key bootstrap

WARNING: This repository is public. Encrypt each secret file under `nixos/`
before you commit it. The `.sops.yaml` rule for `nixos/` matches only file
names that end in `.sops.yaml` or `.sops.yml`.

sops-nix decrypts the secrets of a host when the host activates its
configuration. A host decrypts only with the hybrid post-quantum age identity
(`AGE-SECRET-KEY-PQ-1...`) in `/var/lib/sops-nix/key.txt`.

### The bootstrap option: pre-seed a post-quantum identity during installation

The installation writes a hybrid identity into the key file of the new host. So
the host can decrypt its secrets at its first boot, and k3s can join. The
pinned sops-nix can decrypt with a hybrid identity.

The mechanism follows nixos-config #3540 and #3552:

- Every recipient is post-quantum (`age1pq1...`). This repository made the
  same change in #4303.
- The host configuration sets `sops.age.keyFile` and
  `sops.age.sshKeyPaths = [ ]`. It does not set `sops.age.generateKey`,
  because that option creates a classic key.
- The installation puts the identity into the `--extra-files` directory of
  nixos-anywhere, at `var/lib/sops-nix/key.txt`. The file has mode `0600`.
  The `sops-nix` directory has mode `0700`.

This repository takes the key-file mechanism of #3552. It does not take the
identity that #3552 copies, which is the identity of the operator.

### The identity: a new identity for each host

Each host gets a new hybrid identity of its own (`age-keygen -pq`). Its
recipient goes into the `nixos/` rule of `.sops.yaml` only.

| Identity | Status | What the host can decrypt |
|---|---|---|
| A new identity for the host, with its recipient in the `nixos/` rule only | Chosen | Only the sops files under `nixos/` |
| The operator key, `ben-pq` | Rejected | Every sops file in this repository, and every sops file in nixos-config |
| The cluster key, `home-ops-cluster0-pq`. The cluster also holds it as `flux-system/sops-age`. | Rejected | Every sops file in this repository, also the secrets under `kubernetes/` |

`ben-pq` is the same key as `primary_pq` in nixos-config. `primary_pq` is the
only recipient of every sops file in nixos-config.

Reason for the choice: the host can decrypt only the files under `nixos/`, and
home-ops stays separate from nixos-config. #3761 gives the same reason for
the removal of the shared cachix cache.

### Installation procedure for a new host

CAUTION: Do not commit the key file. This repository is public.

Step 3 of #3760 uses this procedure:

1. On the operator machine, outside the repository, create the identity of
   the host: `age-keygen -pq -o <key file>`.
2. Get its recipient: `age-keygen -y <key file>`.
3. Add the recipient to the `nixos/` rule in `.sops.yaml`. Do not add it to
   another rule.
4. Run `sops updatekeys nixos/secrets/k3s.sops.yaml`. Do the same for each
   other sops file under `nixos/`.
5. Make sure that each of these files holds the recipient of the host:
   `grep -cF "$(age-keygen -y <key file>)" <sops file>` must give `1`.
6. If the cluster token changed, replace it. See "Replace the token" above.
7. Merge the change.
8. Install the host. Use the procedure in "Two-pass remote installation of
   node3" below.

### Two-pass remote installation of node3

nixos-anywhere installs node3 in two passes. Between the two passes, you
format the root partition and commit the hardware configuration. #3760
excludes disko, so no pass runs the `disko` phase of nixos-anywhere.

This procedure covers only the installation. The kexec in step 1 stops k3s
on node3 with no drain. The cluster steps of step 3 of #3760 are not in this
procedure: the Longhorn replica eviction, the node label, the Node object,
and the stale Longhorn disk record.

The operator machine must reach `10.87.42.103` on the LAN. The installer has
no tailscale, so the tailnet path to node3 is not available during the
installation.

Use the LAN address in each `nixos-anywhere` command and each `ssh root@`
command. The ssh alias of the node points at its tailnet address, and the
installer has no tailscale. A raw address gets no identity file from the ssh
config. So add `-i <identity file>` to each command, or use an ssh agent that
holds the key. This command shows the identity file of the alias:

```bash
ssh -G <alias> | grep -E '^(hostname|identityfile) '
```

In the commands, `nixos-anywhere` is
`nix run github:nix-community/nixos-anywhere --`. Run each `nixos-anywhere`
command from the root of the repository, on the operator machine.

1. Boot the installer:

   ```bash
   nixos-anywhere --phases kexec --flake .#node3 <user>@10.87.42.103
   ```

   `<user>` is the admin user of Ubuntu on node3. nixos-anywhere runs kexec
   as this user, with `sudo`. node3 then runs a NixOS installer in RAM. The
   disk does not change. If the installer fails, power cycle node3. node3
   then boots Ubuntu again.

   After the kexec, node3 does not answer ping, and the ssh alias hangs.
   This is correct. Two checks prove that the installer runs:
   1. UniFi shows the MAC address of node3 with the hostname `nixos-installer`.
   2. `ssh -i <identity file> root@10.87.42.103 hostname` prints
      `nixos-installer`.

   The installer uses the ssh host keys of Ubuntu and requests the same
   DHCP address. `root` in the installer accepts the authorised keys of
   `root` and of `<user>` on Ubuntu.
2. Format and mount the disk:
   1. On the operator machine, run this command. Make sure that it prints
      `0`:

      ```bash
      kubectl -n longhorn-system get replicas.longhorn.io \
        -l longhornnode=node3 --no-headers | wc -l
      ```

   2. Log in to the installer: `ssh root@10.87.42.103`.
   3. Run `lsblk -f /dev/nvme0n1`. Make sure that `nvme0n1p1` is the `vfat`
      ESP and that `nvme0n1p2` is the `ext4` root.
   4. CAUTION: Do not format the root partition before node3 holds 0
      Longhorn replicas. The `mkfs.ext4` command deletes Ubuntu and every
      Longhorn replica on node3. Do not format the ESP.

      Format the root partition as `ext4`, with the label `nixos`:

      ```bash
      mkfs.ext4 -L nixos /dev/nvme0n1p2
      ```

   5. Mount the root partition and the ESP:

      ```bash
      mount /dev/disk/by-label/nixos /mnt
      mkdir /mnt/boot
      mount -o umask=077 /dev/nvme0n1p1 /mnt/boot
      ```

   After you format the root partition, node3 has no operating system on
   its disk. If node3 restarts before step 5 is complete, it cannot boot
   from its disk.
3. On the operator machine, get the hardware configuration from the
   installer:

   ```bash
   ssh root@10.87.42.103 nixos-generate-config --root /mnt --show-hardware-config
   ```

   Commit the output as `nixos/machines/<host>-hardware.nix` in a pull
   request. Merge the pull request before step 5.

   The output holds no boot loader setting. The ESP keeps the boot entry of
   Ubuntu, and the firmware can start that entry first. Make sure that the
   pull request also makes the firmware start systemd-boot, for example
   with `boot.loader.efi.canTouchEfiVariables = true`.
4. On the operator machine, prepare the `--extra-files` directory. Use the
   key file that `age-keygen -pq` created for the host in step 1 above:

   ```bash
   umask 077
   dir=$(mktemp -d)
   chmod 0755 "$dir"
   install -d -m 0755 "$dir/var" "$dir/var/lib"
   install -d -m 0700 "$dir/var/lib/sops-nix"
   install -m 0600 <key file> "$dir/var/lib/sops-nix/key.txt"
   ```

   nixos-anywhere copies the directory to `/mnt` with `tar`, and `tar`
   keeps the mode of each directory. So each parent directory of
   `sops-nix` must have mode `0755` (nixos-config #3552). Without it,
   `/var` on the host gets mode `0700`.
5. In the same shell as step 4, install NixOS and restart node3:

   ```bash
   nixos-anywhere --phases install,reboot --extra-files "$dir" \
     --flake .#node3 root@10.87.42.103
   ```

   Then delete the directory: `rm -rf "$dir"`.
6. After the first boot, do these steps from the LAN:
   1. node3 has new ssh host keys. Remove the old key:
      `ssh-keygen -R 10.87.42.103`.
   2. Log in as `ben`: `ssh ben@10.87.42.103`.
   3. Run `sudo tailscale up` with the flags for node3 in
      `docs/runbooks/tailnet-control-plane-access.md`.

### Rejected: the ssh host key through ssh-to-age

Do not add an `ssh-to-age` recipient to `.sops.yaml`, during installation or after the
first boot. `ssh-to-age` converts the ed25519 ssh host key to a classic X25519
recipient (`age1...`).

sops encrypts the data key of a file one time for each recipient. So a file
with a classic recipient keeps a classic copy of its data key in the public
git history. An attacker can copy that ciphertext now and decrypt it later if
X25519 is broken. A classic recipient reverses #4303, and it goes against
nixos-config #3540.

If openssh is enabled, the sops-nix module adds the ed25519 host key to
`sops.age.sshKeyPaths` by default. So each machine file sets
`sops.age.sshKeyPaths = [ ]`.
