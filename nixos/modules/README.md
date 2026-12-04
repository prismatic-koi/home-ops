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
configuration. The host uses an age identity. sops-nix derives that identity
from `/etc/ssh/ssh_host_ed25519_key`. That key exists only after the first
boot of the host.

### The bootstrap option: operator key first, host after its first boot

The repository encrypts each secret file to the two age keys in `.sops.yaml`
first: the cluster key and the operator key. A new host holds neither key. So
at its first boot, the host cannot decrypt its secrets, and k3s cannot join.

After the first boot of a host, do these steps:

1. Get the age recipient of the host:
   `ssh-keyscan -t ed25519 <host> | ssh-to-age`.
2. Add the recipient to the `nixos/` rule in `.sops.yaml`.
3. Run `sops updatekeys` on each secret file that the host needs.
4. Merge the change. Then run `nixos-rebuild switch` for the host.

The repository does not pre-seed the ssh host key at install time. That
option creates the private host key on a second machine. This option keeps the
private host key on the host only.

### CAUTION: a host recipient is not post-quantum

`ssh-to-age` gives a classic X25519 recipient (`age1...`). The two keys in
`.sops.yaml` are post-quantum recipients (`age1pq1...`). sops encrypts the data
key of a file one time for each recipient, so one file can hold both types.
But a file with a classic recipient is only as strong as its classic copy of
the data key. The public git history keeps that copy.

If a file must stay post-quantum, give the host a post-quantum age key
(`age-keygen -pq`) through `sops.age.keyFile`, not the ssh host key. The
pinned sops-nix can decrypt with that key type.
