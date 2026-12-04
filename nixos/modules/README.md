# NixOS modules

The machine files in `nixos/machines/` import the modules in this directory.

| Module | Content | Options |
|---|---|---|
| `k3s-node.nix` | The `services.k3s` configuration, the `k3s-token` sops-nix secret, the host settings that Cilium needs, the time zone (`Pacific/Auckland`), and `fs.inotify.max_queued_events`. | `homeOps.k3sNode.role`: `agent` (node3) or `server` (node0, node1, node2). `homeOps.k3sNode.nodeIP`: the value of `--node-ip`. |
| `longhorn-node.nix` | The host prerequisites of Longhorn: `services.openiscsi`, the `iscsi_tcp` and `dm_crypt` kernel modules, NFS support, the host packages that Longhorn looks for, and the `/usr/local/bin` symlink. | `homeOps.longhornNode.initiatorName`: the iSCSI initiator name. Each host must have a different name. |

## The server role

CAUTION: Do not deploy a host with the server role. The server role sets
neither `services.k3s.clusterInit` nor `services.k3s.serverAddr`. On a new
host, k3s then starts a new cluster. Step 5 of #3760 selects one of the two.

No host in `nixosConfigurations` has the server role. The flake check
`node3-server` builds node3 with the server role, so that CI builds the server
branch of `k3s-node.nix`.

## The k3s join token

`nixos/secrets/k3s.sops.yaml` holds one key, `k3s-token`. `k3s-node.nix`
declares it as a sops-nix secret. `services.k3s.tokenFile` points at the path
of the secret, `/run/secrets/k3s-token`.

The value in the file is the placeholder `placeholder-replace-before-step-3`.
k3s cannot join the cluster with this value. Replace the placeholder before
you install node3.

### Replace the placeholder token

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

### The bootstrap option: pre-seed a post-quantum identity at install

The install writes a hybrid identity into the key file of the new host. So
the host can decrypt its secrets at its first boot, and k3s can join. The
pinned sops-nix can decrypt with a hybrid identity.

The mechanism follows nixos-config #3540 and #3552:

- Every recipient is post-quantum (`age1pq1...`). This repository made the
  same change in #4303.
- The host configuration sets `sops.age.keyFile` and
  `sops.age.sshKeyPaths = [ ]`. It does not set `sops.age.generateKey`,
  because that option creates a classic key.
- The install puts the identity into the `--extra-files` directory of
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

### Install procedure for a new host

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
6. If `k3s-token` holds the placeholder, replace it. See "Replace the
   placeholder token" above.
7. Merge the change.
8. At install, write the identity to `/var/lib/sops-nix/key.txt` on the host,
   through the `--extra-files` directory of nixos-anywhere.

### Rejected: the ssh host key through ssh-to-age

Do not add an `ssh-to-age` recipient to `.sops.yaml`, at install or after the
first boot. `ssh-to-age` converts the ed25519 ssh host key to a classic X25519
recipient (`age1...`).

sops encrypts the data key of a file one time for each recipient. So a file
with a classic recipient keeps a classic copy of its data key in the public
git history. An attacker can copy that ciphertext now and decrypt it later if
X25519 is broken. A classic recipient reverses #4303, and it goes against
nixos-config #3540.

With openssh on, the sops-nix module adds the ed25519 host key to
`sops.age.sshKeyPaths` by default. So each machine file sets
`sops.age.sshKeyPaths = [ ]`.
