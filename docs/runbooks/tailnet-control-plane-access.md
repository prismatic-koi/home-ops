# Tailnet access to the k3s hosts node0-3

## Purpose

The four k3s hosts join the headscale tailnet. This gives an operator two paths
that do not depend on a public port-forward, or on the cloudflared tunnels that
carried SSH to these hosts before #3579 and are now deleted:

- The Kubernetes API server, through the control-plane VIP `10.87.42.2`.
- SSH to each host, on port 22 (issue #3579).

The registration is host state, not IaC. `tailscale up` with a preauth key is a
manual step on every host. A NixOS host gets the tailscale service from its
machine file in `nixos/machines/`. The file sets `--accept-dns=false` at each
boot. The file of a server (`node0.nix`, `node1.nix`, `node2.nix`) also sets
`--advertise-routes=10.87.42.2/32` and IP forwarding. On a host that runs another OS, this
repository does not manage tailscale. Use this runbook when you rebuild a host
or you register it again on the tailnet.

Run each `headscale` command in the headscale pod. A command that needs a
confirmation prompt cannot run without `-it`. So use `--force` where the
command has it:

```bash
kubectl -n networking exec statefulset/headscale -- headscale <command>
```

`--user` on `preauthkeys create` takes the numeric user ID (headscale
v0.29.8). Get the ID from `headscale users list`. Do not use the user name.

## Which host takes which tag

| Hosts | Tag | Advertises a route | Approves a route |
|---|---|---|---|
| node0, node1, node2 | `tag:ts-cp` | `10.87.42.2/32` | Yes, automatically |
| node3 | `tag:ts-node` | No | No |

node3 is the worker node. It is not a control-plane host, and it advertises no
route. It takes a different tag for that reason. `tag:ts-cp` is the
auto-approver identity for the control-plane VIP. A worker host with that tag
can advertise the VIP and approve it. `tag:ts-node` is absent from the
`autoApprovers` block, and it must stay absent.

Both tags are grant destinations for `tcp:22`. Only `tag:ts-cp` carries the
route that serves `tcp:6443`.

## The `tailscale up` invocation — node0, node1, node2

The host registers under the `tag:ts-cp` tag. The tag rides on the preauth key,
not on `--advertise-tags`. headscale 0.28+ rejects a registration that uses a
preauth key and also passes `--advertise-tags`. Mint the key first. The tags `tag:ts-cp` and `tag:ts-node` belong to the
headscale user `homeops`. `<user-id>` is the numeric ID of `homeops` from
`headscale users list` (ID 2 on 2026-12-11):

```bash
headscale preauthkeys create --user <user-id> --tags tag:ts-cp
```

The key is single-use. Do not add `--reusable`. After `tailscale up`, expire the
key with `headscale preauthkeys expire --user <user-id> <key>`.

Copy the key that the command prints. Then run this on the host, as root:

```bash
sudo tailscale up \
  --login-server=https://hs.${SECRET_PUBLIC_DOMAIN} \
  --authkey=<key-from-the-command-above> \
  --advertise-routes=10.87.42.2/32 \
  --accept-dns=false
```

Each flag is load-bearing:

- `--login-server` points the host at the headscale control plane, not the
  public tailscale service.
- `--authkey` consumes the preauth key you minted above. **The tag comes from
  this flag and from nothing else.** If you omit it, `tailscale up` prints a
  registration URL and waits for a browser instead. That path registers the host
  untagged, and an operator then sets the tag by hand, where a typo can enter.
  Read "Repair a host that is registered under the wrong tag" if that happens.
- `--advertise-routes=10.87.42.2/32` advertises the kube-vip control-plane VIP.
  A tailnet client reaches the Kubernetes API server through this route.
- `--accept-dns=false` stops the host from accepting the pushed resolver. Read
  "Why `--accept-dns=false` is load-bearing" before you remove it.

## The `tailscale up` invocation — node3

Mint a preauth key that carries `tag:ts-node`. Use the user `homeops`, as for
`tag:ts-cp`:

```bash
headscale preauthkeys create --user <user-id> --tags tag:ts-node
```

The key is single-use. Do not add `--reusable`. After `tailscale up`, expire the
key with `headscale preauthkeys expire --user <user-id> <key>`.

Copy the key that the command prints. Then run this on node3, as root:

```bash
sudo tailscale up \
  --login-server=https://hs.${SECRET_PUBLIC_DOMAIN} \
  --authkey=<key-from-the-command-above> \
  --accept-dns=false
```

The differences from node0/1/2 are deliberate:

- **There is no `--advertise-routes` flag.** node3 is the worker node. It
  advertises no route. Do not add the flag. If node3 advertises
  `10.87.42.2/32`, the route stays unapproved, because `tag:ts-node` is not an
  auto-approver for that prefix.
- **The tag is `tag:ts-node`, not `tag:ts-cp`.** The tag comes from the preauth
  key in `--authkey`. Do not reuse a `tag:ts-cp` key on node3.
- `--authkey` is as load-bearing here as on node0/1/2. Without it the host
  registers untagged and the `tag:ts-node` grant matches nothing.
- `--accept-dns=false` is the same on all four hosts, for the same reason. The
  next section states it.

## Register a reinstalled host

Use this section after you reinstall a host, for example node3 in step 3 of
#3760. The installation removes the tailscale state. The host then registers
as a new node, with a new tailnet IP and a name with a `-1` suffix (for
example `node3-1`). The old node stays in headscale.

1. Mint a preauth key and run `tailscale up` on the host. Use the section for
   the host above.
2. Read both nodes. Note the ID of the old node and the ID of the new node:

   ```bash
   headscale nodes list
   ```

3. CAUTION: Delete the old node, not the new one. Check the IDs again. Then
   delete it:

   ```bash
   headscale nodes delete --identifier <old-id> --force
   ```

   `kubectl exec` without `-it` cannot answer the prompt, so `--force` is
   necessary.
4. Rename the new node to the old name:

   ```bash
   headscale nodes rename --identifier <new-id> node3
   ```

5. Read the list again. Make sure that the node has the correct name and tag,
   and that its tailnet IP is the one that `ssh` aliases use. Update the
   aliases if the IP changed.
6. Remove the old ssh host key from `known_hosts`. The new install has new
   host keys.

## Repair a host that is registered under the wrong tag

A plain `tailscale up` on a host that is already registered does **not** re-apply
the tags of a new preauth key. Use this section when `headscale nodes list` shows
the wrong tag, or no tag, on a host.

First read the current state. Note the ID and the tag of the host:

```bash
headscale nodes list
```

Then set the tag from the control plane. This replaces the whole tag list of the
node, so name every tag the node must carry:

```bash
headscale nodes tag --identifier <id> --tags tag:ts-node
```

headscale validates the format of the tag, not its presence in `tagOwners`. So a
typo such as `tag:ts-dnode` is accepted and looks correct in the log line. Read
the tag back after you set it:

```bash
headscale nodes list
```

A grant names an exact tag. A node under a tag that no grant names is reachable
by nobody, and a `tests` assertion on the correct tag still fails, because that
tag resolves to no IP addresses.

The host-side alternative is to register again with the correct key:

```bash
sudo tailscale up --force-reauth \
  --login-server=https://hs.${SECRET_PUBLIC_DOMAIN} \
  --authkey=<key-with-the-correct-tag> \
  --accept-dns=false
```

Prefer the control-plane retag. It needs no host access and it changes one field.

## Why `--accept-dns=false` is load-bearing

headscale pushes `100.64.0.14` (the blocky-tailnet resolver) as the global
resolver to every client that accepts DNS. blocky-tailnet runs on this cluster.

If a k3s host accepted that resolver, the host would resolve DNS through blocky.
A cluster outage would then take blocky down. The host would lose the DNS it
needs to recover the cluster. This is a circular dependency: the hosts that
recover the cluster must not depend on the cluster for DNS.

`--accept-dns=false` keeps each host on its own local resolver. The host
resolves DNS during an outage and can recover the cluster.

This applies to node3 as well as to node0/1/2. The comment at
`kubernetes/cluster0/apps/networking/headscale/app/config/config.yaml` names all
four hosts. Keep that claim true.

## SSH over the tailnet

The policy grants `ben@` SSH to both tags:

```
{ "src": ["ben@"], "dst": ["tag:ts-cp"],   "ip": ["tcp:22"] }
{ "src": ["ben@"], "dst": ["tag:ts-node"], "ip": ["tcp:22"] }
```

Each grant opens port 22 only. SSH terminates on the host itself, so the
destination is the tailnet address of the host, in `100.64.0.0/10`. Connect to
that address. `tailscale status` reports it:

```bash
tailscale status | grep node3
ssh <user>@100.64.0.<n>
```

Do not connect to `10.87.42.2` on port 22. That address is the floating
control-plane VIP. A connection to it lands on the host that holds the VIP at
the time, so the target is not predictable. The policy denies port 22 on the
VIP, and the tests block asserts that deny.

## Order of operations after a policy change

The policy names `tag:ts-node`. A headscale policy test fails when its
destination resolves to no IP addresses. So the `tag:ts-node` assertions fail
while no registered node carries that exact tag.

"Registered" is not enough. A node registered under a different tag — including
a typo of the correct tag — leaves `tag:ts-node` resolving to nothing, and the
grant matches no node. Read `headscale nodes list` to confirm the exact tag, and
use "Repair a host that is registered under the wrong tag" to correct it.

On the boot path — the path a ConfigMap edit takes, because Reloader restarts
the pod — headscale logs `policy tests failed at boot; server starting anyway`
and **applies the policy anyway**. Every grant goes live. This includes the SSH
grant for `tag:ts-cp`.

Do **not** run `headscale policy reload` (SIGHUP) while `tag:ts-node` has no
registered node. That path rejects the write and keeps the previous policy live.

## How to verify

Confirm that the host does not accept the pushed resolver:

```bash
tailscale debug prefs | jq .CorpDNS
```

The output must be `false`. If it is `true`, the host accepts the pushed
resolver and the circular dependency is live. Run `tailscale up` again with
`--accept-dns=false`.

Confirm that each host carries the correct tag:

```bash
headscale nodes list
```

node0, node1 and node2 must show `tag:ts-cp`. node3 must show `tag:ts-node`.
Read the tag character by character. `tag:ts-dnode` and `tag:ts-node` differ by
one letter, and headscale accepts both, because it validates the format of a tag
and not its presence in `tagOwners`.

Confirm that the policy tests pass:

```bash
kubectl -n networking logs statefulset/headscale | grep "policy tests failed at boot"
```

The command must return no line. A line names the failed assertions. Read the
previous section before you treat it as an outage.

## Route approval

The `10.87.42.2/32` route is auto-approved. The `autoApprovers` block in
`kubernetes/cluster0/apps/networking/headscale/app/config/policy.hujson` names
`tag:ts-cp` as the approver for this prefix. No operator step approves the route
by hand. The route is live as soon as a `tag:ts-cp` host registers and
advertises the prefix.

node3 needs no route approval. It advertises no route.
