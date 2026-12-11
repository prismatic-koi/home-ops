# kube-vip update runbook

## Purpose

Use this runbook to deploy a change of
`kubernetes/cluster0/bootstrap/kube-vip/kube-vip.yaml` to the servers, for
example a Renovate update of `ghcr.io/kube-vip/kube-vip`. The procedure
switches one server at a time, and the lease holder last.

## Facts

- kube-vip holds the control-plane VIP `10.87.42.2`. Each server (node0,
  node1, node2) runs it as the static pod `kube-vip-<server>`. node3 runs no
  kube-vip pod.
- The server role of `nixos/modules/k3s-node.nix` links
  `/var/lib/rancher/k3s/agent/pod-manifests/kube-vip.yaml` to the manifest in
  the nix store. A merge changes no server.
- A NixOS switch replaces the link. The kubelet reads the directory again in
  20 seconds or less. It then stops the old pod and starts the new pod
  (#4373).
- A change of the manifest only does not change the kernel, the initrd, the
  kernel modules, systemd, glibc or k3s. So it takes the switch path of
  section 1a of `docs/runbooks/nixos-node.md`. k3s and its etcd member do not
  restart.
- The Lease `plndr-cp-lock` in `kube-system` selects the server that holds
  the VIP. The lease duration is 15 seconds, and the retry period is 2
  seconds.
- When the pod of the holder stops, kube-vip releases the lease. Another
  server then takes the VIP. The VIP does not answer for about 2 to 15
  seconds.
- During the rollout, the servers run two versions of kube-vip, and the two
  versions share the lease. The pull request of the update must prove that
  the two versions share the lease correctly.

## Before you start

1. Read the pull request. The closure diff of each server must change only
   the kube-vip manifest, and node3 must not change. If the pull request
   changes more than the manifest, do not use this runbook. Use section 1a of
   `docs/runbooks/nixos-node.md`.
2. Merge the pull request. Go to the root of the repository on the operator
   machine, and update it: `git pull`.
3. Use the ssh aliases of the servers. Section 1a, "Before you deploy", gives
   the reason.
4. Make sure that the three servers are `Ready`, and that each kube-vip pod
   is `Running`:

   ```bash
   kubectl get nodes node0 node1 node2
   kubectl -n kube-system get pods -l app.kubernetes.io/name=kube-vip -o wide
   ```

5. Find the lease holder:

   ```bash
   kubectl -n kube-system get lease plndr-cp-lock \
     -o jsonpath='{.spec.holderIdentity}{"\n"}'
   ```

   Write down the name. Switch the two other servers first, in any order.
   Switch the holder last.

CAUTION: Switch one server at a time. Do all the checks after each server
before you switch the next server. If kube-vip fails on all three servers,
the VIP stops, and Cilium loses the API server.

## Procedure: switch one server

Do these steps for each server. The commands use `node0` as the example.
Replace `node0` with the name of the server.

1. Switch the server:

   ```bash
   nh os switch . --hostname node0 --target-host ben@node0 --elevation-strategy=empty-password --ask
   ```

   Before you answer, read the `dix` package diff. A manifest has no package
   version, so the diff must show no package change. If the diff shows a
   package change, answer no and stop.
2. Wait until the kubelet runs the new pod. The pod name does not change.
   Read the phase and the image:

   ```bash
   kubectl -n kube-system get pod kube-vip-node0 \
     -o jsonpath='{.status.phase} {.spec.containers[0].image}{"\n"}'
   ```

   The output must show `Running` and the image of the manifest. The kubelet
   can take 20 seconds to see the change, plus the time to pull the image.
3. Read the log of the pod:

   ```bash
   kubectl -n kube-system logs kube-vip-node0 \
     | grep -E 'cluster membership|New leader|Error retrieving lease lock'
   ```

   - The output must hold a `cluster membership` line with
     `lock=plndr-cp-lock` and `id=node0`.
   - The output must hold a `New leader` line with `leader=` and the name of
     a server. kube-vip writes this line also when another server holds the
     lease.
   - The newest lines must not be `Error retrieving lease lock` lines. If
     these lines repeat up to the time of the check, kube-vip cannot reach
     the API server.

   If the pod restarts, read the log of the previous container with
   `kubectl logs --previous`. kube-vip `v1.3.2` writes `command failed` and
   the cause before it stops.
4. Read the lease holder again:

   ```bash
   kubectl -n kube-system get lease plndr-cp-lock \
     -o jsonpath='{.spec.holderIdentity}{"\n"}'
   ```

   The holder must be node0, node1 or node2. If you switched a server that
   was not the holder, the holder must not change.
5. Make sure that an API server answers at the VIP:

   ```bash
   kubectl --server https://10.87.42.2:6443 get --raw /livez
   ```

   The command must print `ok`.
6. Make sure that only the lease holder has the VIP on an interface:

   ```bash
   for n in node0 node1 node2; do echo "$n: $(ssh "$n" ip -br addr | grep -c 10.87.42.2)"; done
   ```

   The holder must show `1`. The other servers must show `0`. A kube-vip
   process that the kubelet kills can leave the VIP on the interface.
7. If a check fails, stop. Roll back this server (see "Rollback"). Do not
   switch the next server.

## The lease holder

Switch the holder last, with the same procedure. When its old pod stops,
kube-vip releases the lease, and a server that you already switched takes
it. Expect the VIP to stop for about 2 to 15 seconds.

After the switch, the holder is node0, node1 or node2. It can be the server
that you switched last, if that server takes the lease again.

## Rollback

Use the rollback when the new kube-vip fails on a server. The servers that
still run the old version continue to hold the VIP.

1. On the operator machine, make a branch from `main`. Revert the merge
   commit of the update on that branch:

   ```bash
   git switch -c kube-vip-rollback main
   git revert <merge commit of the update>
   ```

2. Switch each server that runs the new version again, from this branch.
   Use the command of step 1 of the procedure. Do one server at a time.
3. After each server, do steps 2 to 6 of the procedure. The image must be
   the old image.
4. Open a pull request with the revert, and merge it. Until the merge, a
   switch from `main` deploys the failed version again.

CAUTION: Do not change the static-pod file on a server by hand. NixOS owns
the link, and a change by hand makes the server differ from the repository.

If the VIP does not answer, use the address of a server, for example
`kubectl --server https://10.87.42.100:6443`.

## Example: v1.2.3 to v1.3.2 (#4415)

- On 2026-12-12, the holder was node2. If node2 still holds the lease, the
  order is node0 and node1, then node2. Find the holder again on the day of
  the rollout.
- The pull request that closes #4415 holds the proof that `v1.2.3` and
  `v1.3.2` share the lease.
- A `v1.3.2` holder adds the annotation `kube-vip.io/lease-vips` to the
  lease. A `v1.2.3` holder keeps the annotation. Only the Services path of
  kube-vip reads it, and the manifest sets `svc_enable: "false"`.
