# Agent Information

This document contains important context for AI agents working with this repository.

## Repository Overview

This is a GitOps repository managing a Kubernetes homelab cluster using Flux CD. All cluster configuration is stored as code, and Flux automatically reconciles the cluster state with the Git repository.

Note: This repo is public, don't commit anything that does not belong in a public repository

### Key Technologies

- **Flux CD**: GitOps toolkit that continuously reconciles cluster state with Git
- **Kubernetes**: Running on a k3s cluster (cluster name: `cluster0`)
- **Renovate**: Automated dependency updates via GitHub PRs
- **Helm**: Package manager for Kubernetes applications
- **Kustomize**: Template-free way to customize Kubernetes resources

## Repository Structure

```
kubernetes/cluster0/
├── apps/               # Application deployments organized by namespace
├── bootstrap/         # Initial cluster bootstrap configuration
├── flux/              # Flux CD configuration
│   ├── config/        # Cluster-wide settings
│   ├── repositories/  # Helm and Git repositories
│   └── vars/          # Cluster variables and secrets
```

The NixOS tree sits beside `kubernetes/`:

```
flake.nix              # Flake entry point. It defines the NixOS host configurations.
flake.lock             # Pinned flake inputs. The `update-flakes` workflow updates it each week.
nixos/machines/        # One file for each host, for example `node3.nix`.
nixos/modules/         # Shared NixOS modules, and the README of the tree.
nixos/tests/           # Flake checks, for example the hostname-guard test.
```

Read `nixos/modules/README.md` before you change the NixOS tree.

## Flux CD Patterns

### HelmRelease Resources

Applications are deployed using Flux `HelmRelease` resources. After merging PRs:
1. Flux detects the Git change (within ~1 minute by default)
2. Flux reconciles the HelmRelease
3. Helm upgrades the release in the cluster
4. Kubernetes rolls out the new deployment/statefulset

**Force immediate reconciliation:**
```bash
flux reconcile source git home-ops-cluster0
```

**Checking HelmRelease status:**
```bash
# View all HelmReleases
kubectl get helmreleases -A

# Check specific release
kubectl get helmrelease <name> -n <namespace> -o yaml

# Get the chart version
kubectl get helmrelease <name> -n <namespace> -o jsonpath='{.spec.chart.spec.version}'
```

### Kustomization Resources

Flux uses `Kustomization` resources (not to be confused with Kustomize's `kustomization.yaml`) to apply sets of manifests. These are defined in `ks.yaml` files throughout the repository.

## Resource Naming Conventions

⚠️ **CRITICAL**: Resource names in Kubernetes often don't match application names. Always verify actual resource names before running commands.

### Common Patterns in This Repository

| Application | Namespace | Resource Type | Actual Resource Name |
|------------|-----------|---------------|---------------------|
| prometheus-operator | monitoring | Deployment | `prometheus-kube-prometheus-operator` |
| prometheus | monitoring | StatefulSet | `prometheus-prometheus-kube-prometheus` |
| grafana | monitoring | Deployment | `grafana` |
| cert-manager | cert-manager | Deployment | `cert-manager` |
| trust-manager | cert-manager | Deployment | `trust-manager` |
| cloudnative-pg | databases | Deployment | `cloudnative-pg` |
| home-assistant | home | Deployment | `home-assistant` |
| intel-gpu-plugin | kube-system | DaemonSet | `intel-gpu-plugin-intel-gpu-plugin` |
| valkey (searxng) | home | StatefulSet | `searxng-valkey` |
| valkey (blocky) | networking | StatefulSet | `blocky-valkey` |
| reloader | kube-system | Deployment | `reloader` |

### Safe Approach for Finding Resources

Always use this pattern to avoid mistakes:

```bash
# 1. Find the HelmRelease
kubectl get helmreleases -A | grep <app-name>

# 2. List resources in that namespace
kubectl -n <namespace> get all | grep <app-name>

# 3. Check specific resource type
kubectl -n <namespace> get deployments,statefulsets,daemonsets

# 4. Then check rollout with exact names
kubectl -n <namespace> rollout status deployment/<exact-name>
```

## Multiple Instances

Some applications have multiple instances deployed:
- **valkey**: 2 instances (home/searxng, networking/blocky). The third lived in
  `auth` and went with authelia (#3724).
- **blocky**: 1 HelmRelease running 2 replicas (consolidated from separate primary/secondary in #3563)
- **postgres clusters**: Multiple managed by cloudnative-pg operator
- **alloy**: 2 HelmReleases of the `alloy` chart in `monitoring`. `alloy` is a
  DaemonSet that reads pod logs. `alloy-syslog` is a Deployment that receives
  syslog from the UniFi management subnet and the router (#4145, #4148). One Renovate PR updates the chart in both.

Always check all instances when reviewing updates.

## Working with GitHub CLI

This repository uses `gh` for PR management:

The author `app/prismatic-bot` is not always Renovate. See "The flake.lock pull request" below.

```bash
# List PRs (Renovate's app handle in this repo)
gh pr list --state open --author "app/prismatic-bot"

# View PR details
gh pr view <number> --json title,body,files

# Merge PR (do not use --auto; branch protection isn't configured, so --auto
# would just sit waiting forever)
gh pr merge <number> --squash

# Find the Renovate Dashboard issue dynamically (number is not stable)
gh issue list --search "Renovate Dashboard" --author "app/prismatic-bot" \
  --state open --json number --jq '.[0].number'

# View / edit an issue (e.g. to tick Renovate dashboard checkboxes)
gh issue view <number>
gh issue edit <number>
```

## Renovate Configuration

- **Dependency Dashboard**: An issue titled "Renovate Dashboard" authored by
  `app/prismatic-bot` tracks all detected dependencies. The issue number is
  not stable — look it up dynamically (see the `gh issue list --search` snippet
  in "Working with GitHub CLI" above).
- **Rate-Limited PRs**: Renovate can hold PRs back when many are open at once.
  The dashboard surfaces them under a "Rate-Limited" section with a checkbox
  to release them all.
- **Auto-merge**: Enabled for most low-risk updates via
  `.github/renovate/automerge.json5`. Patches auto-merge across all packages;
  minor updates auto-merge for Docker images and Helm charts; all GitHub
  Actions updates auto-merge. Carve-outs that always require a human:
  Tier 1 infrastructure (k3s, cilium, coredns, traefik, flux, kube-vip (`ghcr.io/kube-vip/kube-vip`)) on
  any update type; Tier 2 infrastructure
  (cert-manager, trust-manager, cloudnative-pg, external-dns,
  longhorn, plus the Tier 1 list) on major/minor;
  kube-prometheus-stack minor updates auto-merge (#3929), because the
  `FluxObjectNotReady` alert reports a failed upgrade, but its majors need a
  human (global majors rule);
  databases (postgres*, valkey, redis) on major/minor; home-assistant
  (calendar versioning); seaweedfs (phantom appVersions upstream);
  mosquitto (`eclipse-mosquitto`) on any update type (a release can refuse
  the passwd or acl file and lock out every MQTT client, #3903);
  `ghcr.io/tailscale/tailscale` on any update type (four Deployments pin
  runAsUser/runAsGroup 65534, which depends on facts inside the image, #3688);
  and all
  major updates. Treat `.github/renovate/automerge.json5` as the source of
  truth if this list drifts.
- **kube-vip**: `ghcr.io/kube-vip/kube-vip` is a Tier 1 carve-out, so a
  kube-vip pull request never merges automatically. A merge changes no
  server: each server gets the static-pod manifest at its next NixOS switch.
  Deploy a kube-vip update with `docs/runbooks/kube-vip-update.md`.
- **Schedule**: Runs on the schedule configured by Renovate (Pacific/Auckland
  timezone). The routine-patching task is run by Ben occasionally, not on a
  fixed cadence.
- **Labels**: PRs are labelled with `dep/patch`, `dep/minor`, `dep/major`, and
  package type.

### Renovate Special Checkboxes

The Renovate Dashboard issue contains checkboxes that trigger Renovate actions:
- Creating all rate-limited PRs at once
- Forcing Renovate to run again

## The flake.lock pull request

The `update-flakes` workflow opens a pull request each week. Its title is `chore(deps): update flake.lock`. Its branch is `flake-updates`. Its author is `app/prismatic-bot`, the same author as Renovate. This pull request is not a Renovate pull request. It has no release notes, no `dep/*` labels and no auto-merge rule.

The closure diff of each host is the evidence for the decision. Do not use release notes as evidence for this pull request.

Before a node runs NixOS, a merge of this pull request changes nothing on the cluster.

After a node runs NixOS, use the upgrade decision of #3760:

- If the kernel, the initrd, the kernel modules, systemd or glibc change, drain and reboot the node. Do one node at a time.
- If none of these change, do an in-place switch.

For a NixOS server (node0, node1, node2), follow the subsection "A NixOS server: one etcd member at a time" of section 1a in `docs/runbooks/nixos-node.md`.

## Update Strategy

### Patch Updates (0.0.x)
- Generally safe, contain bug fixes only
- Review release notes briefly
- Can be merged in batches

### Minor Updates (0.x.0)
- New features, backward compatible
- Review release notes for new features
- Check configuration compatibility

### Major Updates (x.0.0)
- **Potential breaking changes**
- Must review upgrade guides
- Check for deprecated configuration options
- Test carefully in monitoring stack

### Security Updates
Priority updates that should be merged quickly:
- Any CVE fixes
- cert-manager / trust-manager (TLS infrastructure)
- Prometheus operator (monitoring)
- Cilium (networking)

## Adding a new monitored app (Prometheus scrape targets)

Prometheus runs with a full default-deny NetworkPolicy (`prometheus-default-deny` in
`monitoring`, blocking both Ingress and Egress). Because of that, **every scrape target
needs TWO NetworkPolicies, not one** — an ingress rule on the target namespace *and*
a reciprocal egress rule on the Prometheus pod. If only the ingress half exists, the
scrape silently times out: `up=0` with a healthy pod, a correct-looking ServiceMonitor,
and a correct-looking ingress rule. This bit us during the Loki/Alloy rollout and was
fixed in #3359; see #3361 for the guardrail that now catches it at PR time.

### The two rules

1. **Ingress on the target**, in the app's own `network-policy.yaml`:
   - Name: `<app>-allow-prometheus-scrape`
   - Selects the target pod, allows ingress from `app.kubernetes.io/name: prometheus`
     in namespace `monitoring`, on the metrics port.
2. **Egress on Prometheus**, in
   `kubernetes/cluster0/apps/monitoring/kube-prometheus-stack/app/network-policy.yaml`:
   - Name: `prometheus-allow-<app>-scrape-egress`
   - Selects `app.kubernetes.io/name: prometheus`, allows egress to the target
     namespace + pod selector, on the same metrics port.

Both rules must reference the **same port**. Common gotcha: the ingress rule uses the
container port name (e.g. `metrics`) resolved via the Service; the egress rule must
use the numeric port (NetworkPolicy `to.ports` does not resolve named ports across
namespaces).

### Checklist when adding a new monitored app

- [ ] App enables its ServiceMonitor (or a raw `ServiceMonitor` YAML is added).
- [ ] Target-side ingress rule `<app>-allow-prometheus-scrape` exists in the app's
      `network-policy.yaml`, allowing `monitoring/prometheus` on the metrics port.
- [ ] **Reciprocal** egress rule `prometheus-allow-<app>-scrape-egress` is added to
      `kubernetes/cluster0/apps/monitoring/kube-prometheus-stack/app/network-policy.yaml`,
      targeting the app's namespace + pod selector + numeric metrics port.
- [ ] After deploy, verify `up{job=~".*<app>.*"} == 1` in Prometheus. `up=0` with a
      healthy pod almost always means the egress half is missing.

The CI job `Prometheus scrape NetworkPolicy lint`
(`.github/workflows/prometheus-scrape-netpol-lint.yaml`, script at
`scripts/lint-prometheus-scrape-netpol.py`) enforces this at PR time. If it fails on a
new app, the fix is almost always "add the missing `prometheus-allow-<app>-scrape-egress`
rule".

## Pods accessing the Kubernetes API server

Any pod that communicates with the Kubernetes API server from a pod on this cluster
(e.g. external-dns, cert-manager, tailscale proxies reading/writing node state Secrets)
needs an **explicit CiliumNetworkPolicy egress allow**, because the cluster enforces
default-deny egress. On this k3s cluster with Cilium `kubeProxyReplacement=true`, the
standard `NetworkPolicy` `ipBlock` rules are silently bypassed -- the kube-apiserver
runs in the host network namespace and Cilium assigns it the `kube-apiserver` entity
identity, not a pod identity. The correct pattern is a bare `toEntities: [kube-apiserver]`
rule with **no `toPorts` restriction**. The reason: Cilium socket-LB translates the
ClusterIP (10.43.0.1:443) to the real apiserver backend (port 6443) **before** egress
policy evaluation, so a `:443`-only `toPorts` rule silently denies the translated traffic
and the pod times out.

**Do:**
```yaml
# kubernetes/cluster0/apps/<namespace>/<app>/app/cilium-network-policy.yaml
apiVersion: cilium.io/v2
kind: CiliumNetworkPolicy
metadata:
  name: <app>-allow-kube-apiserver
  namespace: <namespace>
spec:
  endpointSelector:
    matchLabels:
      # Pod selector for the app
  egress:
    - toEntities:
        - kube-apiserver
```

**Don't:**
- Use bare `NetworkPolicy` `ipBlock` rules (silently bypassed on kubeProxyReplacement=true).
- Add `toPorts: [443]` to the `toEntities: [kube-apiserver]` rule (breaks socket-LB translation).

Working in-tree examples: `coredns-allow-kube-apiserver` in
`kubernetes/cluster0/apps/kube-system/coredns/policy/cilium-network-policy.yaml` and
`cert-manager-allow-kube-apiserver` in
`kubernetes/cluster0/apps/cert-manager/cert-manager/app/cilium-network-policy.yaml`.
Prior occurrences: #2829 (external-dns), #2947 (cnpg), #3381 / #3382 (tailscale).

### The API server proxy to Prometheus

The API server pods proxy and Service proxy to Prometheus on :9090 reach both
replicas. The CiliumNetworkPolicy `prometheus-allow-kube-apiserver-ingress` in
`kubernetes/cluster0/apps/monitoring/kube-prometheus-stack/app/cilium-network-policy.yaml`
admits this path (#4347).

- The API server dials the pod IP from the host network namespace. If the pod
  runs on a different node, Cilium on the pod node gives the SYN the identity 7
  (`reserved:kube-apiserver`, `reserved:remote-node`). Without the rule,
  `prometheus-default-deny` drops the SYN with `POLICY_DENIED` (#4348).
- Cilium admits the local host. So without the rule, the proxy works only to
  the replica on the node of the API server that serves the call. A call to
  one replica does not prove that the rule works.
- The rule names only the entity `kube-apiserver`, on TCP 9090. Do not add
  `remote-node` or `host`.
- The rule also selects `app.kubernetes.io/instance: prometheus-kube-prometheus`.
  It does not select `prometheus-fleet-ingest-0`.
- The Hubble UI hides this drop by default, because the flow has the label
  `reserved:remote-node`. Use `hubble observe` through hubble-relay.

The prometheus-operator admission webhooks have the same path. The
CiliumNetworkPolicy `prometheus-operator-allow-kube-apiserver-ingress` admits
the entity `kube-apiserver` on TCP 10250, the container port (#4427). The
webhook Service maps port 443 to 10250. No listener uses 9443.

## Public DNS is opt-in (external-dns)

external-dns publishes a public record **only** for an object that carries this
label:

```yaml
dns.home-ops/public: "true"
```

The chart value that enforces it lives in
`kubernetes/cluster0/apps/networking/external-dns/app/helm-release.yaml`:

```yaml
labelFilter: dns.home-ops/public=true
```

The chart renders that value as the `--label-filter` argument on the Deployment
(#3525).

`labelFilter` is a named chart key, not a passthrough like the old `extraArgs`
form. Chart 1.21.1 sets `additionalProperties: true`, so a dropped or renamed
key renders **silently without the flag** — the fail-open regression #3597
guards against.

The CI job `external-dns lint`
(`.github/workflows/external-dns-lint.yaml`, script at
`scripts/lint-external-dns.py`) runs two checks over one `flate build`
render. It matches the #3361 and #3519 lints, and each check fails loudly if
the object it needs is absent from the render, so a broken or empty render
never passes vacuously.

1. **label-filter (#3597).** Asserts the rendered external-dns Deployment
   carries exactly one `--label-filter=dns.home-ops/public=true`. If it fails
   after a chart bump, the fix is almost always to restore the `labelFilter`
   value above.
2. **source-to-RBAC (#3601).** For every `--source=<name>` argument on the
   rendered Deployment, asserts the rendered ClusterRole grants that source's
   RBAC exactly once — for example `--source=gateway-httproute` requires
   `httproutes` in `gateway.networking.k8s.io`. The chart generates RBAC from
   its `sources:` value, not from `extraArgs`, and accepts both forms without
   an error (#3600). A source left in `extraArgs` renders a byte-identical
   Deployment argument set with no RBAC, so external-dns cannot list the
   objects it names and the Deployment crash-loops. This is fail-closed, not
   the #3522 fail-open shape: it breaks the deploy, it does not withdraw
   records. The fix is to declare the source in `sources:`, never in
   `extraArgs`. A resource granted more than once (for example a stale manual
   `rbac.additionalPermissions` block overlapping a chart-generated rule) also
   fails. The source-to-resource mapping comes from chart 1.21.1
   `templates/clusterrole.yaml` and the `external-dns.hasGatewaySources`
   helper.

The two checks were consolidated into one script and one workflow (#3601)
because both read the same rendered external-dns objects, and a second
full-tree `flate` render on every PR costs real minutes.

### `ipv4` is hand-managed, not generated (#3787)

`ipv4.${SECRET_PUBLIC_DOMAIN}` is the apex A record that every other public
hostname CNAMEs to, via the `external-dns.kubernetes.io/target` annotation on
the traefik Gateway. It is maintained by hand in Cloudflare, not by
external-dns:

| Reason | Detail |
|---|---|
| No source reads it | `service` is deliberately not in the external-dns `sources:` list (`ingress`, `crd`, `gateway-httproute`). external-dns never lists Service objects, so an annotation on `svc/traefik` is unreadable regardless of what the traefik chart propagates. |
| The cluster cannot generate the value | The record must point at the public WAN address. `svc/traefik` carries only the private LAN address `${TRAEFIK_IP}`. A generated record would resolve the whole public estate to an unroutable RFC1918 address. |

A `gateway.infrastructure.annotations` block once tried to reach `svc/traefik`
with this hostname; it was inert for the reasons above and was removed.

#### Rendering `flate` output locally

CI renders with `flate`, the version pinned in
`.github/workflows/flate.yaml`. Use `scripts/render.sh` to get
the same render locally — the script and CI both use `flate`, so the local
render is no longer an approximation:

```bash
scripts/render.sh
```

It prints the path to the rendered manifest on stdout, and nothing else on
stdout. Feed that path to either lint script:

```bash
rendered=$(scripts/render.sh)
python3 scripts/lint-httproute-dns-decision.py --rendered "$rendered"
python3 scripts/lint-external-dns.py --rendered "$rendered"
```

The script leaves the render file in place on exit — it does not delete it. The
script cannot know when you are done reading it, so cleanup is yours: remove
the file yourself once you have finished with it.

`flate` cannot open a linked worktree, where `.git` is a pointer file: it
treats the source as remote, fails on the absent deploy key, blocks about 62
kustomizations, and never exits (#3659, #3700). Three agents lost real time
to this hang during the migration. `scripts/render.sh` works around it by
cloning `.bare` into a throwaway ordinary clone, pointing that clone's origin
at the exact `ssh://` URL the cluster's `GitRepository` uses, copying the
caller's working-tree content — including uncommitted changes — into the
clone, and rendering from inside the clone. **Never run `flate` directly
against a linked worktree** — always go through the script.

The script makes no commit, no push, and no change of any kind to your
worktree or to `.bare`. It cleans up its temporary directory on success, on
failure, and on interrupt.

`scripts/render.sh` needs `flate` 0.7.0 or later. An earlier `flate` stops
with `unknown flag: --supply`.

##### Placeholder values for SOPS keys (`kubernetes/flate-supply.yaml`)

`flate` cannot decrypt SOPS data. Since 0.7.0 it removes every encrypted key
from the objects that it reads. The `substituteFrom` Secret `cluster-secrets`
then has no readable keys. Without a supplied value, each `${VAR}` from it
renders as an empty string. An empty `${SECRET_PUBLIC_DOMAIN}` gives the
traefik wildcard `Certificate` an empty `metadata.name`, and the render fails.

`kubernetes/flate-supply.yaml` gives each key of `cluster-secrets` a
placeholder value. CI passes the file with `--supply` to every `flate`
command, and `scripts/render.sh` passes it too. `flate test`, the three lint
renders and `scripts/render.sh` also pass `--strict-substitutions`. The
`flate diff` job does not. Both sides of the diff read the PR copy of the
file, so a PR that removes a key and its last reference fails on the
`default/` side, which still has the reference. Do not add
`--strict-substitutions` to the diff job. The file is reference-only input:

- Flux never applies it. The `GitRepository` reads only `kubernetes/cluster0`.
- `flate` reads it to resolve references. `flate` never emits it as an object.
- It sits under `kubernetes/`, so the path filter of every render workflow
  matches a change to it.

Rules for the file:

- Every value must be an obvious placeholder: a `placeholder-` string, an
  `.invalid` name, or an address in `192.0.2.0/24`. This repository is
  public. Never copy a decrypted value into the file.
- When you add a key to `cluster-secrets.sops.yaml`, add the same key to
  `kubernetes/flate-supply.yaml`. If a referenced key is absent, the strict
  renders fail with `variable not set (strict mode)`.
- A supplied value only resolves a reference: a `substituteFrom` input or a
  `valuesFrom` input. It does not fill an encrypted key in an emitted object.
  So a placeholder for any other SOPS Secret changes nothing in the render.
  The remaining `SOPSUnreadable` warnings in the `flate` output are expected.

##### `flate diff` reads the `main` ref of each checkout

The `GitRepository` `home-ops-cluster0` declares `ref.branch: main`. In diff
mode, `flate` resolves that ref in each checkout, and renders the working
tree only when `main` points at `HEAD`:

- If the checkout has no `main` ref, `flate` tries an SSH fetch, and the
  render fails.
- If `main` points at a different commit, `flate` renders that commit. The
  diff is then wrong, with no error.

The pull request checkout in CI is a detached merge commit. So the diff job
points `refs/heads/main` at `HEAD` in that checkout before it runs `flate
diff`.

`scripts/render.sh` runs only `flate build`, so it does not cover a local
`flate diff`. To run one:

1. Make two ordinary clones, not linked worktrees, outside any worktree:
   `pull` for the branch and `default` for `main`.
2. In each clone, run
   `git remote set-url origin ssh://git@github.com/prismatic-koi/home-ops`.
   Do not add `.git`. If the origin is a local path, for example `.bare`,
   `flate` treats the source as remote and hangs (#3659, #3700).
3. In `pull`, run `git update-ref refs/heads/main HEAD`.
4. From the parent directory of the two clones, run the diff:

```bash
flate diff kustomization \
  --path pull/kubernetes/cluster0/flux \
  --path-orig default/kubernetes/cluster0/flux \
  --supply pull/kubernetes/flate-supply.yaml
```

##### No local fallback renderer

There is no local fallback renderer. `flate` is expected on every system
where this repo's work happens. When a host has no `flate`, the fallback is
the CI `flate` run on the pull request.

An object without the label is invisible to external-dns. It gets **no** public
A/CNAME record and **no** `k8s.` TXT ownership record.

Every HTTPRoute that declares a hostname must carry the label with an explicit
value — `"true"` to publish, `"false"` to keep the hostname private (#3519).
`"false"` changes nothing at runtime: the filter matches `"true"` only, so a
`"false"` route stays invisible to external-dns. A missing label is a defect,
not a private default — CI fails it (see "CI enforces the decision" below). A
route that declares no hostname needs no label.

Before #3518 the default was the reverse: every HTTPRoute was published unless
it carried `external-dns.kubernetes.io/controller: none`. A route added
without that annotation got a public record silently. That is the defect the
label fixes.

### Withdrawing the record reduces discoverability, not reachability

Removing the label, and so withdrawing the public record, does not make a
service unreachable from the internet. traefik routes by the HTTP `Host`
header. Every hostname bound to a listener is served by that listener,
whether or not a public record exists for it. A client sets its own name
resolution, with `curl --resolve` or an `/etc/hosts` entry. No privilege is
needed, and the change has no effect on our DNS. Hostnames are not secret:
they appear in public certificate transparency logs.

The control is the listener a route binds to, not the DNS record. See
"Two exposure tiers: the listener routes, the Service exposes" below for
the mechanism that removes reachability.

### Same commit is not same time — use expand-then-contract

A change that makes a controller **more selective** — a label filter, an
annotation filter, a selector narrowing, a scope reduction — must land as two
commits, not one:

1. **Expand:** add the labels or annotations. No behaviour change. Wait for
   Flux to reconcile, then verify every target object carries the marker on
   the live cluster.
2. **Contract:** enable the filter, in a later, separately-reconciled commit.

Putting the marker and the filter in the same commit does not make them take
effect at the same time. The controller's HelmRelease and the app
Kustomizations reconcile independently, so the filter can go live before Flux
has finished re-rendering every target object with its marker. In that
window the controller acts on a partial view.

This bit us in PR #3522 (the #3518 external-dns rollout): the label and the
`--label-filter` landed in one commit, and the label took roughly 75-100
seconds to render onto all HTTPRoutes. external-dns restarted with the
filter active inside that gap, saw four routes still unlabelled, and
withdrew 8 records (4 CNAMEs plus their `k8s.` TXT ownership records),
causing a ~5 minute public DNS outage. It self-healed at the next 5-minute
`--interval` reconcile, because `policy: sync` re-creates as readily as it
deletes — a permanent render failure would have caused a permanent outage.

Between the two commits, confirm every target object carries the marker on
the live cluster before enabling the filter — do not rely on the commit
having merged.

### The label means "published", not "should be public"

#3518 changed the **mechanism** and kept the published set identical. Every
hostname that external-dns published at the time carries the label. So the
label on a given route means "external-dns publishes this hostname today". It
does not mean someone decided the hostname belongs on the public internet.

Only five hostnames are *intended* to stay public:

| Hostname | Why |
|---|---|
| `hs` | headscale control plane. **Permanent** — see below. |
| `plex` | family and guest native apps |
| `jellyfin` | family and guest native apps |
| `home-assistant` | mobile app, webhooks, voice |
| `requests` | guest-facing request UI (overseerr) |

Every other labelled route is a **tailnet-migration candidate**. Its comment
says so.

`search` was the first candidate to complete that migration. #3553 added the
internal resolution paths and #3555 withdrew the public record, so the route
now carries `dns.home-ops/public: "false"` and has left the labelled set. See
"Count of unlabelled routes: zero" below for what resolves the hostname now.

`hs.${SECRET_PUBLIC_DOMAIN}` can never be made tailnet-only. A tailscale client
must reach headscale to register and to re-key, so a tailnet-gated control plane
is a circular dependency.

### Removing the label withdraws public DNS — do not do it alone

`policy: sync` is unchanged, so removing the label makes external-dns delete the
record on the next reconcile. **That is not the same as making a service
internal-only. For most hostnames here it makes the service unreachable from
everywhere.**

The reason is the client resolver path, not the cluster:

- headscale pushes `1.1.1.1` and `8.8.8.8` as the global resolvers, so a
  tailnet client resolves app hostnames through **public DNS even on the LAN**.
- blocky pins **no** name: there is no `customDNS` block at all
  (`kubernetes/cluster0/apps/networking/blocky/app/config.yaml`). `unifi` lost
  its pin in wave E (#3722) and `auth` went with authelia (#3724). Every name
  falls through to the public upstreams.
- coredns does not serve the public domain, and there is no wildcard, no
  `conditional` upstream block, and no k8s-gateway.

So for a hostname with no headscale `extra_records` pin, the public record
**is** the only resolution path today, LAN included.

**Never remove the label as a bulk operation.** Withdraw a hostname one service
at a time, as part of that service's tailnet migration, and land internal
resolution for it in the same change. `prometheus.ts` is the pilot for that
pattern (#3466): a `*.ts.${SECRET_PUBLIC_DOMAIN}` hostname, a tailscale proxy, a
tailnet ACL, and no public record.

### `--label-filter` is global, not per-source

The flag applies to **every** enabled source, not only `gateway-httproute`. The
effective source set is `ingress`, `crd` and `gateway-httproute`. So:

- A `DNSEndpoint` needs the label as well. The repository holds none today, so
  the `crd` source publishes no record. Add the label to the first
  `DNSEndpoint` someone writes, or external-dns never sees it.
- Any future `Ingress` object needs the label to publish a record.

Since #3598 every source sits in one place: the chart value `sources:` in
`kubernetes/cluster0/apps/networking/external-dns/app/helm-release.yaml`. No
`--source=` argument remains in `extraArgs`. Declare a new source in that list.
The chart generates the gateway RBAC from `sources:`, so a source declared
through `extraArgs` has no permission to read the objects it names.

Enumerate every active source before you touch this flag. Do not check
`gateway-httproute` alone. One review did, and it nearly deleted a live record
that came from the `crd` source: `tun.${SECRET_PUBLIC_DOMAIN}`, published by the
cloudflared app (#3518). That app and its record are gone (#3581). The `crd`
and `ingress` sources stay enabled, so the same mistake is still available.

### external-dns deletes only a record it owns

Ownership is a TXT record, not the `dns.home-ops/public` label. Removing the
label does not withdraw a record that external-dns does not own —
`plan.calculateChanges` filters deletes through `FilterEndpointsByOwnerID`, so
an unowned record stays in the zone whatever the label says.

The ownership TXT record uses one of two naming schemes:

- legacy: `k8s.<host>`
- current: `k8s.<type>-<host>`, for example `k8s.cname-seaweedfs`

Check both schemes. A check of only one scheme gives a false negative: it
reports a record as unowned when the ownership TXT uses the other scheme.

Before you rely on a label change to withdraw a record, check ownership for
that hostname in Cloudflare. Most records in this zone hold no ownership TXT
under either scheme, so most label flips are inert, and a manual delete in
Cloudflare is the only way to withdraw the record. external-dns logs an
unowned record each loop as `missing owner label` or `owner id does not
match`. Check the logs before you assume a record is managed here.

### Worked example — publish a new hostname

Most hostnames come from a bjw-s `app-template` HelmRelease. Add `labels` to the
route, beside `hostnames`:

```yaml
# kubernetes/cluster0/apps/<namespace>/<app>/app/helm-release.yaml
  values:
    route:
      app:
        labels:
          # Public DNS opt-in (#3518). State why the hostname must be public.
          dns.home-ops/public: "true"
        hostnames: ["{{ .Release.Name }}.${SECRET_PUBLIC_DOMAIN}"]
        parentRefs:
          - name: traefik-gateway
            namespace: networking
            sectionName: websecure
```

For a raw HTTPRoute manifest, put the label in `metadata.labels`:

```yaml
# kubernetes/cluster0/apps/<namespace>/<app>/app/httproute.yaml
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata:
  name: <app>
  namespace: <namespace>
  labels:
    # Public DNS opt-in (#3518). State why the hostname must be public.
    dns.home-ops/public: "true"
```

The `grafana` chart uses the same `route.<name>.labels` key as `app-template`.

To keep a new hostname private, set the label to `"false"` and state why in a
comment. `"false"` is a recorded decision; an absent label is a forgotten one,
and CI rejects it. Do not copy the old
`external-dns.kubernetes.io/controller: none` annotation onto new objects.
One route still carries it — `monitoring/kube-prometheus-stack/app/httproute.yaml`
— and keeps it as deliberate defence in depth.

For a private raw HTTPRoute the label goes in `metadata.labels`:

```yaml
metadata:
  labels:
    # Private DNS decision (#3519). State why the hostname stays private.
    dns.home-ops/public: "false"
```

### CI enforces the decision

`.github/workflows/httproute-dns-decision-lint.yaml`
(`scripts/lint-httproute-dns-decision.py`) fails a pull request when a rendered
HTTPRoute declares a hostname and carries no valid `dns.home-ops/public` label.
It lints `flate build` output, so it also catches a route a chart emits
with no repository-side `route:` block. The value must be the string `"true"`
or `"false"`; an unquoted boolean or any other value fails. The failure message
names the namespace, the route, the source file, and the exact label line to
add. The usual fix is to add that one line.

### Count of unlabelled routes: zero

Since #3519 no HTTPRoute is unlabelled: every route carries
`dns.home-ops/public` set to `"true"` or `"false"`. The count of each value
drifts with every migration — do not write a count here, check it live:

```bash
kubectl get httproute -A -o json \
  | jq -r '.items[] | .metadata.labels["dns.home-ops/public"]' \
  | sort | uniq -c
```

For most `"false"` routes the reason is already on record elsewhere: it is
tailnet-only (see "Two exposure tiers" below), and no route on the tailnet
tier needs a row here. A route earns a row in the table below only when its privacy reason is
not already explained by its tier — both rows below carry mechanism detail
recorded nowhere else:

| Route | Declares a hostname? | Value | Why it is private |
|---|---|---|---|
| `monitoring/prometheus-ts-web` | Yes, `prometheus.ts.…` | `"false"` | Tailnet-only pilot (#3466). The `"false"` keeps it off public DNS. **Do not change it to `"true"`.** It also keeps `external-dns.kubernetes.io/controller: none` as defence in depth. |
| `home/searxng` | Yes, `search.…` | `"false"` | Withdrawn from public DNS in #3555, the contract half of an expand-then-contract migration. The headscale `nameservers.split` entry plus the `extra_records` pin (#3553) are the only resolution path left: #3631 removed the blocky `customDNS` pin, and #3648 moved the route to the tailnet-only `websecurets` listener, so the hostname has no LAN path at all. **That headscale pin is load-bearing — remove it and no client resolves the hostname.** Change the value to `"true"` only to roll the withdrawal back. |

Do not remove any of these labels, and do not add a row for a route whose
privacy reason is already covered by its tier.

### Verify

```bash
# Every labelled route. Expect the full published set, not a subset.
kubectl get httproute -A -l dns.home-ops/public=true

# Labelled DNSEndpoint objects. Expect no results: the repository holds none
# since #3581. A result means someone added one — check that it is deliberate.
kubectl get dnsendpoint -A -l dns.home-ops/public=true

# Every route carries the label since #3519 (value true or false). Expect NO
# route with an empty PUBLIC column — CI fails a missing label.
kubectl get httproute -A -L dns.home-ops/public

# What external-dns actually generates.
kubectl -n networking logs deploy/external-dns --tail=500 \
  | grep "Endpoints generated from"
```


## The blocky customDNS block is empty: no hostname resolves on the LAN

There is **no `customDNS` block** in
`kubernetes/cluster0/apps/networking/blocky/app/config.yaml`. It holds no
pins, so **no hostname resolves on the LAN** (#3724, parent #3718).

`auth` was the last pin. #3724 deleted authelia, so the name it answered no
longer exists. `unifi` lost its pin in wave E (#3722) when it moved to the
tailnet tier.

The retired LAN tier had no pin either. Its address `10.87.42.16` returned to
the LB-IPAM pool when #3723 deleted the `traefik-lan` Service and the
`websecurelan` listener, so no address is left for such a pin to name.

A pin exists to bootstrap **critical infrastructure** when the cluster is
broken. It is not a general pattern for the internal resolution of an ordinary
application. Before you add one back, confirm both: the hostname names an
infrastructure tool, **and** its route binds the public `websecure` listener,
whose address (`TRAEFIK_IP`) a pin can name. No route on the tailnet-only
`websecurets` listener has a LAN address for a pin to point at.

`traefik`, `longhorn` and `hubble` are tailnet-only and hold no pin. **The
break-glass path for all three is `kubectl port-forward`**, which needs a
working kubeconfig and no name resolution at all:

```bash
# traefik: browse http://localhost:8080/dashboard/ -- the route rewrites the
# prefix, and a port-forward does not.
kubectl -n networking port-forward svc/traefik-dashboard 8080:80
kubectl -n longhorn-system port-forward svc/longhorn-frontend 8081:80
kubectl -n kube-system port-forward svc/hubble-ui 8082:80
```

The operator accepted that tradeoff in #3718: no hostname resolves on the LAN
for these three, and the tailnet is the only browser path.

`port-forward` works for those three because each is a Service with a real pod
behind it. It does NOT work for a selectorless external-service route, whose
Service has no pod for `port-forward` to attach to. Two such routes exist:
`unifi` and `nas0`. `unifi` is tailnet-only as well (since #3722), but its
break-glass path is a direct LAN browse to the physical UniFi controller at
`UNIFI_IP` (`svc/unifi` proxies to that box; it has no pod). `nas0` is the same
shape, reached at `NAS0_IP`. Neither is a `kubectl port-forward` target — do
not document one for them.

An ordinary application does not get a pin. Reach it through the tailnet, and
let the headscale ACL act as its access control. A pin on an application
widens access to the whole LAN, a wider set than the tailnet ACL admits.

#3609 added pins for four ordinary applications by copying an earlier pin,
without asking why that pin existed. #3629 removed all five. That is the
failure mode to avoid: a pin copied from another pin, with no check of why the
original existed. No pin remains to copy.

## Two exposure tiers: the listener routes, the Service exposes

A route becomes unreachable through listener binding, not through DNS
withdrawal. See "Withdrawing the record reduces discoverability, not
reachability" above.

The **listener** decides routing. The **Service** decides exposure. One
entrypoint can have more than one Service in front of it, and the Service type
controls who can reach it. #3635 holds the original three-tier design; #3718
retired the middle LAN tier, and #3723 deleted its Service and listener.

| Tier | Reachable from | Service | Listener |
|---|---|---|---|
| Public | internet, LAN, tailnet | `traefik`, LoadBalancer. The gateway forwards 443 to it. | `websecure` |
| Tailnet | tailnet only | `traefik-ts`, **ClusterIP** | `websecurets` |

**The LAN tier is retired (#3718, #3719, #3723).** `traefik`, `longhorn` and
`hubble-ui` were its only members and are now tailnet-only. The `traefik-lan`
Service and the `websecurelan` listener are deleted, and the address
`10.87.42.16` returned to the LB-IPAM pool. No LAN browser path exists for any
hostname — use `kubectl port-forward` for break-glass.

Both listeners carry the same wildcard certificates, so a route serves the
same certificates on either. The public `websecure` listener holds no route
for a tailnet-only hostname, so a `Host`-header request to the public address
returns 404, whatever the client resolves.

### How to select a tier

- **Public** — one `parentRefs` entry, `websecure`.
- **Tailnet** — one `parentRefs` entry, `websecurets`, and no other listener.

**A route can carry `websecure` and `websecurets` together. That shape is not
a tier.** No route carries this shape today. It is legitimate in exactly one
case:

- **The expand phase of a migration.** A route gains `websecurets` before it
  loses `websecure`, so the tailnet path is live before the public path goes.
  #3522 records the outage that follows when those two steps land together.
  The shape is temporary: the next commit removes `websecure`.

`auth` held the only other dual-bind (#3720). #3724 deleted authelia, the
route and the lint exception together, so the exposure-tier lint now permits
**zero** dual-binds — every route binds exactly one listener. Do not add a
named exception to re-permit one.

**This cluster runs no forward-auth provider (#3724).** Every tailnet-only
route is unauthenticated, and its listener binding is the whole access
control. The `forwardauth-authelia` Middleware no longer exists, so a route
that names it fails to attach.

The retired LAN tier showed why a LAN LoadBalancer is not private: `traefik-lan`
was a LoadBalancer, and the Cilium L2 announcement policy matches every node, so
its address answered ARP across the whole LAN and any LAN host reached its
routes with `curl --resolve`. That is why the tier was deleted rather than
populated. Do not re-create a LAN LoadBalancer in front of the gateway.

**A tailnet-only route is private because no LAN address exists for its
listener**, not because a rule denies access. `traefik-ts` is a ClusterIP
Service, so the ts-web tailscale proxy is the only path in. There is no
allow-list to misconfigure. `traefik-ts` must never become a LoadBalancer and
must never take an address from the LB-IPAM pool. `expose.default` must stay
`false` on the `websecurets` entrypoint, or the chart publishes it on the
public address.

The tailnet tier is the default, including for a tool you need to **repair** a
broken cluster. `kubectl port-forward` is the break-glass path for such a tool,
and it needs a working kubeconfig and no name resolution. No LAN listener
exists since #3723.

### Membership today

The tailnet tier today includes `changedetection-io`, `zigbee2mqtt`, `uptime`,
`octoprint`, `search`, `prometheus.ts`, `grafana`, `seaweedfs`, `traefik`,
`longhorn`, `hubble-ui`, `lidarr`, `prowlarr`, `qbittorrent`, `radarr`,
`sabnzbd`, `sonarr`, `feed` (miniflux), `nas0` and `unifi` (#3648, #3665,
#3667, #3719, #3720, #3721, #3722). `auth` is gone: #3724 deleted authelia and
its route, so no route binds two listeners any more.
Check live membership rather than trusting this list — it drifts with every
migration wave:

```bash
kubectl -n networking get gateway traefik-gateway \
  -o jsonpath='{range .status.listeners[*]}{.name}{"\t"}{.attachedRoutes}{"\n"}{end}'
```

Step 6 of #3635 renamed `traefik-private` to `traefik-lan` and `websecurepriv`
to `websecurelan` (#3654). #3723 then deleted both when it retired the LAN
tier, so neither object exists any more.

### `sectionName` fails silently

A route that names a listener which does not exist is not attached to the
Gateway. It reports `Accepted=False reason=NoMatchingParent`, and nothing else
surfaces the failure. `networking/httpsredirect` stayed in this state for a
long time, masked by a redirect at the entrypoint — the route was deleted in
#3675 once this was noticed, since the entrypoint redirect made the route dead
weight.

After you change a route's `sectionName`, confirm that the service is still
reachable on its intended path. Do not confirm only that it stopped being
reachable on the old path — that check alone can pass while the route is
attached to no listener at all.

### An egress NetworkPolicy for a tailnet-only route must name the container port

The kube-apiserver note above ("Pods accessing the Kubernetes API server")
covers socket-LB address translation. The same mechanism translates the port.
Cilium socket-LB rewrites a ClusterIP and its Service port to the backing
pod's IP and container port, before egress policy evaluation. An egress
`NetworkPolicy` `toPorts` rule must name the container port. A rule that
names the Service port denies the translated traffic when the Service's
`targetPort` differs from its `port`. This broke the tailnet path in #3623
and was fixed in #3625.

### From traefik v3.8, the `default` TLSOption does not apply to the Gateway listeners

From traefik v3.8, the `default` TLSOption does not apply to the Gateway
HTTPS listeners `websecure` and `websecurets`. traefik builds the TLS options
of each listener in code and does not read `spec.listeners[].tls.options`.
The operator accepted this regression (#4249).

- `sniStrict` is not enforced on these listeners. A client with no SNI or an
  unknown SNI gets the default wildcard certificate.
- The TLS 1.2 minimum on these listeners comes from the Go default for a TLS
  server, not from traefik.
- `tlsOptions.default` must stay in the HelmRelease. traefik uses it as the
  fallback when two routers on one entrypoint serve one host name with
  different TLS options.

The listener binding is still the access control, so the exposure tiers do
not change. The upstream issue is
https://github.com/traefik/traefik/issues/13818.

## Exposure tiers are a labelled, linted decision

A route's exposure tier is the listener it binds, and that is the whole access
control for a tailnet-only route. See "Two exposure tiers" above for the
mechanism: `websecure` sits behind the `traefik` LoadBalancer (public);
`websecurets` sits behind `traefik-ts`, a ClusterIP Service with no LAN
address, reachable only through the ts-web tailnet proxy (tier 3). Every tier-3
route is unauthenticated: authelia is deleted (#3724) and this cluster runs no
forward-auth provider at all. So one `sectionName` changed from `websecurets`
to `websecure`, in one file, puts an unauthenticated administrator interface on
the public internet, with no other signal.

The DNS label does not stop this. #3635 records that withdrawing a public DNS
record reduces discoverability, not reachability, because traefik routes by the
HTTP `Host` header. The listener binding is the control.

### The tier label

Every HTTPRoute that declares a hostname carries `exposure.home-ops/tier`, on
the same object as `dns.home-ops/public`:

| Label value                       | Meaning                                   |
|-----------------------------------|-------------------------------------------|
| `exposure.home-ops/tier: "1"`     | Public tier. Binds `websecure`.           |
| `exposure.home-ops/tier: "3"`     | Tailnet-only tier. Binds `websecurets`.   |
| No label (route has a hostname)   | CI fails — the tier decision is missing.  |

The value is a **quoted string**, `"1"` or `"3"`, matching the quoting
discipline #3519 enforces for `dns.home-ops/public`. An unquoted number fails
the lint. Tier 2 (the retired LAN tier, `websecurelan`) is not a valid value:
its listener was deleted in #3739.

The label lives next to the route so that **changing a tier is a visible,
reviewable, labelled edit** — not an implicit consequence of a `sectionName`
change a reviewer can miss. To move a route between tiers, change the label AND
the `sectionName` together; the lint fails if they disagree.

### Zero exceptions: every route binds exactly one listener

The lint permits **no** dual-bind. Every route that declares a hostname binds
exactly one listener, matching its tier.

`auth/authelia` was the one named exception (#3720, #3741). #3724 deleted
authelia, its route and the exception together, so the lint now carries no
exception at all.

Do not add one back. A named exception is how a second listener on a tier-3
route gets normalised, and that is the exact public-exposure mistake this lint
exists to catch.

### CI enforces it

`.github/workflows/exposure-tier-lint.yaml`
(`scripts/lint-exposure-tier.py`) fails a pull request when a rendered
HTTPRoute that declares a hostname carries no valid tier label, or when its
listener binding does not match its tier. It lints `flate build` output,
because a route's `sectionName` and label can come from a chart `route:` block,
not only a raw manifest. A render with no HTTPRoute fails loudly, never
vacuously (#3601). The failure message names the namespace, the route, the
source file, and the expected `sectionName`. The usual fix is to make the label
and the `sectionName` agree.

This cluster runs no forward-auth provider (#3724), so this lint is the **only**
control against a tailnet-only route moved to the public listener. Nothing else
would catch it.

## Cilium Helm chart minor/major upgrades

Cilium CRDs (especially `ciliumnodeconfigs.cilium.io`) track deprecated apiVersions in their
`status.storedVersions` field **independently** of live objects. When upgrading Cilium to a
version that removes an apiVersion from the CRD spec, the Kubernetes API will block that
change if any version still exists in `status.storedVersions` — even if zero objects of
that version exist on the cluster.

**Real incident**: cilium Helm chart 1.19.6 -> 1.20.0 (PR #3414) caused `cilium-operator`
CrashLoopBackOff (`createCRDs` hook failed) because `ciliumnodeconfigs.cilium.io` had
`v2alpha1` in its `status.storedVersions` leftover from a prior install. The 1.20 release
removed v2alpha1 from spec.versions, triggering the conflict. The dataplane (cilium agents)
remained healthy throughout.

### Preflight checklist before merging a Cilium minor/major chart bump

**1. Check for stale apiVersions in Cilium CRDs:**
```bash
# Check the main CRD that most often has stale versions
kubectl get crd ciliumnodeconfigs.cilium.io -o jsonpath='{.status.storedVersions}'

# Also check the full CRD for spec.versions to compare
kubectl get crd ciliumnodeconfigs.cilium.io -o jsonpath='{.spec.versions[*].name}'
```

If `storedVersions` contains any versions NOT in `spec.versions`, investigate the new
Cilium chart version's CRD to see if it drops those versions.

**2. Verify zero live objects of deprecated versions** (safety gate):
```bash
# If storedVersions lists v2alpha1, for example:
kubectl get ciliumnodeconfigs.v2alpha1 2>&1 | grep -i 'No resources'
```

**3. If you find a stale version AND the new Cilium release removes it from spec.versions:**

Before merging, patch the CRD to prune the stale version from status:
```bash
kubectl patch crd ciliumnodeconfigs.cilium.io --subresource=status --type=merge \
  -p '{"status":{"storedVersions":["v2"]}}'
```

Adjust the version list to match the new Cilium chart's `spec.versions`. Wait for the
patch to complete, then proceed with the merge.

### Key insight

**Zero live objects of a deprecated version does NOT guarantee a safe upgrade.** The
`status.storedVersions` field is managed independently by Kubernetes and is not cleaned
up automatically just because no objects use that version. Always check both `spec.versions`
(what the CRD declares) and `status.storedVersions` (what Kubernetes thinks is in use).

If upgrade fails with `Unable to update CRD ... storedVersions` or similar, the operator
crashed during the createCRDs hook — check operator pod logs and rerun the patch command above.

## Changing an allocatable IP range or address pool

Any change to an allocatable IP range (a `CiliumLoadBalancerIPPool` block, a DHCP
range, a metallb pool, or similar) must enumerate the reserved infrastructure
addresses that fall inside the proposed range and confirm each one is excluded.
At minimum, check the range against:

- the LAN router (`10.87.42.1`)
- the kube-vip control-plane VIP (`10.87.42.2`)
- the cluster nodes' InternalIPs (`10.87.42.100`-`.103`)
- NAS0_IP, the physical Synology (`10.87.42.200`)

A narrowing fix can silently become a widening one at the other end of the range —
see PR #3521, where fixing the lower bound of the Cilium LB-IPAM pool first
introduced a new upper-bound overreach into the node IPs and NAS0_IP, caught only
by a human second pass after two review rounds passed it. State the reserved
addresses you checked, and the result, in the PR description.

## A UDP LoadBalancer Service must use externalTrafficPolicy Local

On this cluster, a LoadBalancer Service that carries UDP must set
`externalTrafficPolicy: Local`.

Cilium runs with DSR and BGP. With `Cluster`, BGP advertises the address from
every node, and the router sends each flow to one node. If that node has no
pod, Cilium forwards the datagram to the pod node with an IPv4 option. The
datagram never arrives (#4145, #4156). With `Local`, only the pod node
advertises the address.

Known side effect: Cilium L2 announcements do not obey `Local`. The L2 lease
node can hold the address and run no pod. A client that uses ARP instead of
BGP then loses its datagrams (see the description of #4156).

## Renaming a LoadBalancer Service orphans its Cilium L2 announcement

Renaming a LoadBalancer Service deletes the old object and creates a new
one. Cilium drops the old `cilium-l2announce-*` lease for that Service and
does not create one for the new Service.

The result is silent, and every ordinary check looks healthy:

- The Service exists, with `type: LoadBalancer`.
- LB-IPAM has assigned the address, and `status.loadBalancer.ingress` shows
  it.
- EndpointSlices are populated and the backend pods are ready.
- The NetworkPolicy permits the port.
- `kubectl get svc` looks entirely normal.

The address answers nothing, because it is never ARP-announced, so no LAN
client can reach it.

**The direct signal is the absence of a lease**, not a failed connection
check:

```bash
kubectl -n kube-system get lease | grep l2announce
```

After you rename a LoadBalancer Service, run this check. Do not rely on a
connection test alone to confirm the rename worked.

**Do not diagnose this with ping.** The traefik ingress NetworkPolicies
permit TCP only, so ICMP fails for a working address as well as a broken
one. In one investigation, `ping` reported 100% loss for a healthy address.
Use a TCP probe instead, and compare against a known-good address:
`curl` returning `000` means unreachable, and `404` means reachable with no
route matched.

**Recovery:** delete the Service and let Flux recreate it. The create event
makes Cilium claim a new lease. In one case, the lease appeared within 30
seconds and the address answered about a minute later, once the router's
ARP entry refreshed. Rolling the cilium agent DaemonSet also works, but it
is far heavier — that action affects the CNI for the whole cluster.

## Init Containers

Some applications use init containers that must complete before the main container starts:
- **home-assistant**: Uses `git-sync` init container to pull config from Git
- Check pod status carefully - `Init:0/1` is normal during startup

## Best Practices

1. **Never assume resource names** - Always verify with `kubectl get`
2. **Check all namespaces** - Some apps have multiple instances
3. **Read existing configs** - Understanding current setup helps assess safety
4. **Merge sequentially** - Multiple PRs merged in parallel cause conflicts
5. **Wait for Flux reconciliation** - Allow 1-2 minutes after merge for Flux to act, or force with `flux reconcile source git home-ops-cluster0`
6. **Verify HelmRelease status** - Don't just check pods, check the HelmRelease
7. **Check init containers** - Some pods take longer to start due to init steps
8. **Review major updates carefully** - Check upstream docs for breaking changes

## Cluster Timezone

The cluster is configured for **Pacific/Auckland** timezone. Consider this when reviewing scheduled jobs and maintenance windows.
