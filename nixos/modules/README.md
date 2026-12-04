# NixOS modules

The machine files in `nixos/machines/` import the modules in this directory.
This directory holds no module yet.

## Modules that step 2 adds

Step 2 of #3760 adds these two modules:

| Module | Content |
|---|---|
| `k3s-node.nix` | The `services.k3s` configuration. The role of the node is a parameter: server with embedded etcd (node0, node1, node2), or agent (node3). |
| `longhorn-node.nix` | The host prerequisites of Longhorn: `services.openiscsi`, the `iscsi_tcp` kernel module, NFS support, and the `/usr/local/bin` symlink. |

Step 2 also adds the k3s join token. It is the first sops-nix secret.

## Secrets and the host-key bootstrap

WARNING: This repository is public. Encrypt each secret file under `nixos/`
before you commit it. The `.sops.yaml` rule for `nixos/` matches only file
names that end in `.sops.yaml` or `.sops.yml`.

sops-nix decrypts the secrets of a host when the host activates its
configuration. A host decrypts only with the hybrid post-quantum age identity
(`AGE-SECRET-KEY-PQ-1...`) in `/var/lib/sops-nix/key.txt`.

### The bootstrap option: pre-seed a post-quantum identity at install

The install writes the hybrid identity into the key file of the new host. So
the host can decrypt its secrets at its first boot, and k3s can join.

This option follows the decision of nixos-config #3540 and #3552:

- Every recipient is post-quantum (`age1pq1...`). This repository made the
  same change in #4303.
- The host configuration sets `sops.age.keyFile` and
  `sops.age.sshKeyPaths = [ ]`. It does not set `sops.age.generateKey`,
  because that option creates a classic key.
- The install copies one hybrid identity into the `--extra-files` directory
  of nixos-anywhere, at `var/lib/sops-nix/key.txt`. The file has mode `0600`.
  The `sops-nix` directory has mode `0700`.
- nixos-config #3552 copies the hybrid identity of the operator. The recipient
  of that identity is already in `.sops.yaml`, so the host needs no new
  recipient.

CAUTION: Do not commit the key file. The identity of the operator decrypts
each sops file in this repository, also the files under `kubernetes/`. A host
that holds it can read all of them. To limit a host to the files under
`nixos/`, give the host a new hybrid identity (`age-keygen -pq`). Then add its
recipient to the `nixos/` rule before the install.

The pinned sops-nix can decrypt with a hybrid identity.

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
