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
configuration. The host uses an age identity. In the current configuration,
sops-nix derives that identity from `/etc/ssh/ssh_host_ed25519_key`. A host
identity exists only after the first boot of the host.

### The bootstrap option: operator key first, host after its first boot

The repository encrypts each secret file to the two age keys in `.sops.yaml`
first: the cluster key and the operator key. A new host holds neither key. So
at its first boot, the host cannot decrypt its secrets, and k3s cannot join.
After the first boot, the operator adds a recipient for the host.

The repository does not pre-seed a host key at install time. That option
creates the private host key on a second machine. This option keeps the
private host key on the host only.

### CAUTION: the type of the host key is an open decision

Do not add a host recipient before step 3 of #3760 decides the type of the
host key. Since #4303, every recipient in `.sops.yaml` is post-quantum
(`age1pq1...`). A classic host recipient reverses #4303 for each file that
names it.

sops encrypts the data key of a file one time for each recipient, so one file
can hold both types. But a file with a classic recipient is only as strong as
its classic copy of the data key. The public git history keeps that copy.

| Host key | Recipient | Result |
|---|---|---|
| The ssh host key, through `ssh-to-age`. This is the sops-nix default. | Classic X25519 (`age1...`) | The file is not post-quantum. |
| An age key that `age-keygen -pq` creates on the host, set with `sops.age.keyFile` | Post-quantum (`age1pq1...`) | The file stays post-quantum. The pinned sops-nix can decrypt with this key type. |

The sops-nix option `sops.age.generateKey` creates a classic key only. It does
not give a post-quantum key.

### Add a host after its first boot

After step 3 decides the type of the host key, do these steps:

1. Get the age recipient of the host:
   - For the ssh host key, run `ssh-keyscan -t ed25519 <host> | ssh-to-age`.
   - For a post-quantum key, run `age-keygen -y <key file>` on the host.
2. Add the recipient to the `nixos/` rule in `.sops.yaml`.
3. Run `sops updatekeys` on each secret file that the host needs.
4. Merge the change. Then run `nixos-rebuild switch` for the host.
