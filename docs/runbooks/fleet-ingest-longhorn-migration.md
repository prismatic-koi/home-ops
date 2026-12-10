# fleet-ingest: move the TSDB from `local-path` to Longhorn

## Purpose

This runbook moves the TSDB of `prometheus-fleet-ingest-0` from its
`local-path` volume on node0 to a Longhorn volume, and keeps the data
(#4388). The operator runs it one time.

Step 6 of #3760 formats the disk of node0. The format deletes the
`local-path` volume. No other copy of the fleet data exists, and no remote
write goes out of the instance. So do this migration before step 6 of
#3760.

No step changes the HA pair `prometheus-kube-prometheus`. Every command
names a fleet-ingest object.

CAUTION: Do not delete the `local-path` volume before step 10. Step 10
comes after the checks of step 8. Until step 10, the `local-path` volume
is the rollback.

## Facts, 2026-12-11

| Item | Value |
|---|---|
| Prometheus CR | `monitoring/fleet-ingest`, `replicas: 1`, `retention: 90d`, `retentionSize: 8GB`. No out-of-order window. |
| StatefulSet | `monitoring/prometheus-fleet-ingest`. `persistentVolumeClaimRetentionPolicy` is `Retain` for `whenDeleted` and `whenScaled`. `terminationGracePeriodSeconds: 600`. |
| PVC | `monitoring/prometheus-fleet-ingest-db-prometheus-fleet-ingest-0`, 10 Gi, `local-path`. It has no owner reference. |
| PV | `pvc-d2099a86-352e-4c91-b8d5-baa7ce234512`, reclaim policy `Delete`, node0. Directory `/var/lib/rancher/k3s/storage/pvc-d2099a86-352e-4c91-b8d5-baa7ce234512_monitoring_prometheus-fleet-ingest-db-prometheus-fleet-ingest-0`. |
| TSDB | Subdirectory `prometheus-db` of the volume. 18 blocks, 348 MiB. WAL 9 MiB. The oldest sample is from 2026-09-14, 88 days old. |
| Versions | prometheus-operator `v0.95.2`. Prometheus `v3.16.0`. Kubernetes `v1.36.7+k3s1` on node0 and node1, `v1.36.6+k3s1` on node2. |
| Flux | Kustomization `flux-system/cluster-apps-prometheus-fleet-ingest`, interval 30m. |
| Writers | Alloy on roaming devices, `prometheus.remote_write` over the tailnet, with the default `wal` and `queue_config` settings (nixos-config `modules/services/alloy/default.nix`). |
| Readers | The Grafana datasource `Prometheus (Fleet Ingest)`, and tools that query `ts-metrics-ingest`. They get errors during the stop. The Grafana alert rule `prism-spawn-budget-95` queries this datasource from 08:00 to 09:00 NZ time, with `execErrState: Error`. A stop in that window sends an error email. |

## How the parts behave

### A change of the storage class does not move the data

The pull request of #4388 changes `storageClassName` in
`spec.storage.volumeClaimTemplate` to `longhorn`. The operator cannot
update the StatefulSet in place, because Kubernetes forbids a change of
`volumeClaimTemplates`. So the operator deletes the StatefulSet and creates
it again with the new template.

The new StatefulSet looks up the PVC by its name. If a PVC with that name
exists, the StatefulSet uses it, whatever its storage class. So after the
merge, the pod starts again on the same `local-path` volume, with all of
its data.

The StatefulSet creates a PVC from the template only when no PVC with that
name exists. That PVC is empty. Thus, if the pod starts while no PVC has
the expected name, Prometheus starts with no data.

### What stops Prometheus and keeps it stopped

Three actions stop Prometheus, and each one blocks a different writer:

- `flux suspend` stops Flux. Flux then does not apply the Prometheus CR
  from Git.
- `spec.paused: true` on the CR stops the operator. The operator takes no
  action for a paused CR.
- `kubectl scale --replicas=0` on the StatefulSet stops the pod. The pod
  gets `SIGTERM`, and Prometheus closes the TSDB.

Pause the CR before you scale the StatefulSet. If the CR is not paused, the
operator sees the change of the StatefulSet and sets 1 replica again.

A clean close of the TSDB deletes the file `prometheus-db/lock`. If the
file is there after the pod stops, Prometheus did not close the TSDB. The
copy in step 5 refuses to run in that case.

### How the copy keeps the ownership and the modes

A pod on node0 mounts the `local-path` PVC read-only at `/src`, and a new
Longhorn PVC at `/dst`. It runs as root with `cp -a`, which keeps the mode,
the owner, the group, and the times of each file.

The pod then compares the two trees. It compares the mode, the owner and
the group of each entry, and the SHA-256 of each file. If one value is
different, the pod fails.

The pod sets no `fsGroup`. So the kubelet does not change the ownership of
the `local-path` volume when it mounts it.

### How the Longhorn volume gets the expected PVC name

A PVC name cannot change. So step 6 moves the Longhorn PV from the
temporary PVC to a new PVC with the expected name:

1. Set the reclaim policy of both PVs to `Retain`. Then a delete of a PVC
   does not delete its volume.
2. Delete the temporary PVC and the old PVC. Both PVs go to `Released`.
3. Write the expected PVC name into `spec.claimRef` of the Longhorn PV,
   with no `uid`. Kubernetes then keeps the PV for a PVC with that name.
4. Create the PVC with the expected name and `volumeName` set to the
   Longhorn PV. Kubernetes binds the two.

The rollback uses the same method to bind the `local-path` PV again.

### The writers buffer during the stop

Each device keeps unsent samples in the Alloy WAL and retries while
Prometheus is down. Alloy deletes unsent samples that are older than 8
hours (`max_keepalive_time`).

Prometheus accepts a sample only if it is at most 1 hour older than the
newest sample in its head. This instance has no out-of-order window. A
request with one rejected sample gets HTTP 400, and Alloy drops the full
request.

The expected gap in the data:

- If the stop lasts less than 1 hour, no gap is expected. The samples of
  the stop arrive late, after the start.
- If the stop lasts more than 1 hour, each device that was online gets a
  gap. The gap is about the stop time minus 1 hour.
- A device that was offline during the stop gets no gap from the stop.

The counter `prometheus_tsdb_out_of_bound_samples_total` counts the rejected
samples. Roaming devices already cause some rejects.

Steps 4 to 7 are the stop. Plan 1 hour for them. The copy itself takes
less than 5 minutes at the current size.

## Order of the steps

1. Merge the pull request (step 1). The merge is safe at any time,
   because the pod starts again on the existing PVC. After the merge, Git
   holds the final state, so step 9 changes nothing.
2. Record the baseline, protect the `local-path` volume, and create the
   Longhorn volume (steps 2 and 3). Prometheus runs.
3. Stop Prometheus, copy, move the PVC name, and start Prometheus (steps 4
   to 7). Flux stays suspended until step 9.
4. Do the checks (step 8). Then resume Flux (step 9).
5. Delete the `local-path` volume (step 10), only after the checks pass
   and the first WAL checkpoint on Longhorn is complete.

Obey these rules:

- Do not start step 4 before step 1 is complete.
- From step 4 to step 7, the StatefulSet has 0 replicas, and the CR stays
  paused. In step 6, no PVC has the expected name for a short time. If the
  pod starts then, Prometheus starts on a new empty volume.
- Do not delete the PVC so that the StatefulSet creates a Longhorn PVC.
  That PVC is empty.

## Before you start

- Make sure that node0 is not cordoned and runs k3s. The copy pod must run
  on node0.
- Make sure that every Longhorn volume reports `healthy`:

  ```bash
  kubectl -n longhorn-system get volumes.longhorn.io \
    -o custom-columns=NAME:.metadata.name,ROBUSTNESS:.status.robustness
  ```

- Plan the stop (steps 4 to 7) outside 08:00 to 09:00 NZ time. See the
  "Readers" row in the facts.
- You need `kubectl`, `flux`, `curl` and `jq`.
- Run all steps in one shell. The steps use shell variables. Write down
  each value that a step tells you to record. If the shell stops, set the
  variables again from your notes.

## Procedure

### Step 1. Merge the pull request

1. Merge the pull request that adds this runbook (#4388).
2. Apply it now:

   ```bash
   flux reconcile kustomization cluster-apps-prometheus-fleet-ingest --with-source
   ```

3. The operator deletes the StatefulSet and creates it again. First, wait
   until the new StatefulSet has the new class. Then wait until the pod is
   ready. The old StatefulSet also has a ready pod, so keep this order.

   ```bash
   until [ "$(kubectl -n monitoring get statefulset prometheus-fleet-ingest \
     -o jsonpath='{.spec.volumeClaimTemplates[0].spec.storageClassName}' 2>/dev/null)" = longhorn ]; do
     sleep 5
   done
   kubectl -n monitoring wait --for=jsonpath='{.status.readyReplicas}'=1 \
     statefulset/prometheus-fleet-ingest --timeout=15m
   ```

4. Read the log of the operator:

   ```bash
   kubectl -n monitoring logs deploy/prometheus-kube-prometheus-operator --since=30m \
     | grep fleet-ingest | grep 'recreating StatefulSet'
   ```

   Expect one line. The line shows the reason: the API server forbids the
   change of `volumeClaimTemplates`.
5. Make sure that the PVC did not change:

   ```bash
   kubectl -n monitoring get pvc prometheus-fleet-ingest-db-prometheus-fleet-ingest-0 \
     -o jsonpath='{.spec.storageClassName} {.spec.volumeName}{"\n"}'
   ```

   The output must be
   `local-path pvc-d2099a86-352e-4c91-b8d5-baa7ce234512`.

Rollback: if the pod does not start, revert the change of
`storageClassName` in `prometheus.yaml`. The operator creates the
StatefulSet again with the `local-path` template. The pod uses the same
PVC.

### Step 2. Record the baseline and protect the `local-path` volume

1. Record the name of the `local-path` PV:

   ```bash
   OLD_PV=$(kubectl -n monitoring get pvc prometheus-fleet-ingest-db-prometheus-fleet-ingest-0 \
     -o jsonpath='{.spec.volumeName}')
   echo "OLD_PV=$OLD_PV"
   ```

2. In a second shell, open a port-forward to the pod. Keep it open. When
   the pod stops, the port-forward stops. Open it again after step 7.

   ```bash
   kubectl -n monitoring port-forward pod/prometheus-fleet-ingest-0 19090:9090
   ```

3. In the first shell, define the query function. It counts the series
   that have a sample in the day before a point. Devices are often offline,
   so a shorter window can find no sample.

   ```bash
   fleet_count() {
     curl -fsS http://127.0.0.1:19090/api/v1/query \
       --data-urlencode 'query=count(last_over_time({__name__=~".+"}[1d]))' \
       --data-urlencode "time=$1" \
       | jq -r '.data.result[0].value[1] // "NO DATA"'
   }
   ```

4. Record a point 45 days ago, and the number of series in the day before
   that point. The point is older than 30 days and younger than the 90-day
   retention.

   ```bash
   T_OLD=$(( $(date +%s) - 45 * 86400 ))
   BASELINE_OLD=$(fleet_count "$T_OLD")
   echo "T_OLD=$T_OLD BASELINE_OLD=$BASELINE_OLD"
   ```

   `BASELINE_OLD` must be a number. If it is `NO DATA`, no device sent
   data in that day. Run `T_OLD=$(( T_OLD - 86400 ))`, then run the last
   two commands again.
5. Record the rejected samples so far:

   ```bash
   curl -fsS http://127.0.0.1:19090/metrics | grep '^prometheus_tsdb_out_of_bound_samples_total'
   ```

6. Set the reclaim policy of the `local-path` PV to `Retain`:

   ```bash
   kubectl patch pv "$OLD_PV" -p '{"spec":{"persistentVolumeReclaimPolicy":"Retain"}}'
   kubectl get pv "$OLD_PV" -o jsonpath='{.spec.persistentVolumeReclaimPolicy}{"\n"}'
   ```

   The output must be `Retain`. With `Retain`, a delete of the PVC keeps
   the directory on node0.

Rollback: not necessary. `Retain` has no effect while the PVC exists.

### Step 3. Create the Longhorn volume

Create the volume before the stop, so that the stop is shorter.

1. Create the temporary PVC:

   ```bash
   kubectl create -f - <<'EOF'
   apiVersion: v1
   kind: PersistentVolumeClaim
   metadata:
     name: fleet-ingest-tsdb-longhorn
     namespace: monitoring
   spec:
     storageClassName: longhorn
     accessModes: [ReadWriteOnce]
     resources:
       requests:
         storage: 10Gi
   EOF
   ```

2. Wait until it is bound, and record the name of its PV:

   ```bash
   kubectl -n monitoring wait --for=jsonpath='{.status.phase}'=Bound \
     pvc/fleet-ingest-tsdb-longhorn --timeout=5m
   NEW_PV=$(kubectl -n monitoring get pvc fleet-ingest-tsdb-longhorn \
     -o jsonpath='{.spec.volumeName}')
   echo "NEW_PV=$NEW_PV"
   ```

Rollback: delete the temporary PVC. Longhorn deletes the empty volume.

```bash
kubectl -n monitoring delete pvc fleet-ingest-tsdb-longhorn
```

### Step 4. Stop Prometheus

The stop starts here. Record the time.

1. Record a point 10 minutes ago, and the number of series in the day
   before that point. The end of that day is in the head and the WAL, not
   in a block.

   ```bash
   T_HEAD=$(( $(date +%s) - 600 ))
   BASELINE_HEAD=$(fleet_count "$T_HEAD")
   echo "T_HEAD=$T_HEAD BASELINE_HEAD=$BASELINE_HEAD"
   ```

2. Suspend the Flux Kustomization:

   ```bash
   flux suspend kustomization cluster-apps-prometheus-fleet-ingest
   ```

3. Pause the Prometheus CR:

   ```bash
   kubectl -n monitoring patch prometheus fleet-ingest --type merge -p '{"spec":{"paused":true}}'
   ```

4. Scale the StatefulSet to 0, and wait until the pod is gone. The grace
   period is 600 seconds.

   ```bash
   kubectl -n monitoring scale statefulset prometheus-fleet-ingest --replicas=0
   kubectl -n monitoring wait --for=delete pod/prometheus-fleet-ingest-0 --timeout=11m
   ```

5. Make sure that the three blocks are in place:

   ```bash
   kubectl -n flux-system get kustomization cluster-apps-prometheus-fleet-ingest \
     -o jsonpath='{.spec.suspend}{"\n"}'
   kubectl -n monitoring get prometheus fleet-ingest -o jsonpath='{.spec.paused}{"\n"}'
   kubectl -n monitoring get statefulset prometheus-fleet-ingest -o jsonpath='{.spec.replicas}{"\n"}'
   ```

   The output must be `true`, `true` and `0`.

Rollback: see "Rollback, case A".

### Step 5. Copy the TSDB

1. Create the copy pod. The API server returns a Pod Security warning,
   because the pod runs as root. The warning is expected. The namespace
   does not enforce the policy.

   ```bash
   kubectl create -f - <<'EOF'
   apiVersion: v1
   kind: Pod
   metadata:
     name: fleet-ingest-tsdb-copy
     namespace: monitoring
   spec:
     restartPolicy: Never
     automountServiceAccountToken: false
     nodeSelector:
       kubernetes.io/hostname: node0
     containers:
       - name: copy
         image: docker.io/rancher/mirrored-library-busybox:1.37.0@sha256:101b4afd76732482eff9b95cae5f94bcf295e521fbec4e01b69c5421f3f3f3e5
         securityContext:
           runAsUser: 0
           runAsGroup: 0
         command: ["sh", "-c"]
         args:
           - |
             set -euo pipefail
             if [ -e /src/prometheus-db/lock ]; then
               echo "STOP: /src/prometheus-db/lock exists. Prometheus did not close the TSDB." >&2
               exit 1
             fi
             cp -a /src/. /dst/
             cd /src
             find . -mindepth 1 -exec stat -c '%a %u %g %n' {} + | sort > /tmp/src.meta
             find . -type f -exec sha256sum {} + | sort -k 2 > /tmp/src.sum
             cd /dst
             find . -mindepth 1 ! -path './lost+found' ! -path './lost+found/*' \
               -exec stat -c '%a %u %g %n' {} + | sort > /tmp/dst.meta
             find . -type f ! -path './lost+found/*' -exec sha256sum {} + | sort -k 2 > /tmp/dst.sum
             diff /tmp/src.meta /tmp/dst.meta
             diff /tmp/src.sum /tmp/dst.sum
             echo "entries: $(wc -l < /tmp/src.meta) files: $(wc -l < /tmp/src.sum)"
             du -sh /src/prometheus-db /dst/prometheus-db
             echo COPY-OK
         volumeMounts:
           - name: src
             mountPath: /src
             readOnly: true
           - name: dst
             mountPath: /dst
     volumes:
       - name: src
         persistentVolumeClaim:
           claimName: prometheus-fleet-ingest-db-prometheus-fleet-ingest-0
           readOnly: true
       - name: dst
         persistentVolumeClaim:
           claimName: fleet-ingest-tsdb-longhorn
   EOF
   ```

2. Wait until the pod stops. Then read its log:

   ```bash
   while :; do
     phase=$(kubectl -n monitoring get pod fleet-ingest-tsdb-copy -o jsonpath='{.status.phase}')
     echo "$phase"
     case "$phase" in Succeeded|Failed) break ;; esac
     sleep 5
   done
   kubectl -n monitoring logs fleet-ingest-tsdb-copy
   ```

   The phase must be `Succeeded`, and the last log line must be `COPY-OK`.
3. Delete the copy pod. The pod must be gone before step 6 can delete the
   PVCs.

   ```bash
   kubectl -n monitoring delete pod fleet-ingest-tsdb-copy
   ```

If the phase is `Failed`:

- If the log starts with `STOP: ... lock exists`, do "Rollback, case A".
  Prometheus then opens the TSDB on the `local-path` volume and repairs it
  from the WAL. Case A deletes the temporary PVC, so start again at step
  3.
- If `diff` shows a difference, delete the copy pod and do step 5 again.
  If it fails a second time, do "Rollback, case A".

Rollback: see "Rollback, case A". The copy pod mounts the `local-path`
volume read-only, so the copy does not change it.

### Step 6. Give the Longhorn volume the expected PVC name

1. Make sure that nothing can start the pod. Do step 4.5 again. The output
   must be `true`, `true` and `0`. Also make sure that the copy pod is
   gone:

   ```bash
   kubectl -n monitoring get pod prometheus-fleet-ingest-0 fleet-ingest-tsdb-copy
   ```

   The output must be two `NotFound` errors.
2. Set the reclaim policy of the Longhorn PV to `Retain`:

   ```bash
   kubectl patch pv "$NEW_PV" -p '{"spec":{"persistentVolumeReclaimPolicy":"Retain"}}'
   ```

3. Delete the temporary PVC:

   ```bash
   kubectl -n monitoring delete pvc fleet-ingest-tsdb-longhorn
   kubectl get pv "$NEW_PV" -o jsonpath='{.status.phase} {.spec.persistentVolumeReclaimPolicy}{"\n"}'
   ```

   The output must be `Released Retain`.
4. CAUTION: Do this sub-step only if the reclaim policy of the `local-path`
   PV is `Retain`. With `Delete`, the PVC delete deletes the data on node0.

   ```bash
   kubectl get pv "$OLD_PV" -o jsonpath='{.spec.persistentVolumeReclaimPolicy}{"\n"}'
   ```

   If the output is not `Retain`, stop. Then do "Rollback, case A".
5. Delete the old PVC:

   ```bash
   kubectl -n monitoring delete pvc prometheus-fleet-ingest-db-prometheus-fleet-ingest-0
   kubectl get pv "$OLD_PV" -o jsonpath='{.status.phase} {.spec.persistentVolumeReclaimPolicy}{"\n"}'
   ```

   The output must be `Released Retain`. The data stays in the directory
   on node0. From now on, no PVC has the expected name until sub-step 7.
6. Keep the Longhorn PV for a PVC with the expected name:

   ```bash
   kubectl patch pv "$NEW_PV" --type merge -p '{"spec":{"claimRef":{
     "name":"prometheus-fleet-ingest-db-prometheus-fleet-ingest-0",
     "namespace":"monitoring","uid":null,"resourceVersion":null}}}'
   kubectl wait --for=jsonpath='{.status.phase}'=Available pv/"$NEW_PV" --timeout=2m
   ```

7. Create the PVC with the expected name:

   ```bash
   kubectl create -f - <<EOF
   apiVersion: v1
   kind: PersistentVolumeClaim
   metadata:
     name: prometheus-fleet-ingest-db-prometheus-fleet-ingest-0
     namespace: monitoring
     labels:
       app.kubernetes.io/instance: fleet-ingest
       app.kubernetes.io/managed-by: prometheus-operator
       app.kubernetes.io/name: prometheus
       operator.prometheus.io/name: fleet-ingest
       operator.prometheus.io/shard: "0"
       prometheus: fleet-ingest
   spec:
     storageClassName: longhorn
     volumeName: ${NEW_PV}
     accessModes: [ReadWriteOnce]
     resources:
       requests:
         storage: 10Gi
   EOF
   ```

8. Make sure that the PVC is bound to the Longhorn PV:

   ```bash
   kubectl -n monitoring wait --for=jsonpath='{.status.phase}'=Bound \
     pvc/prometheus-fleet-ingest-db-prometheus-fleet-ingest-0 --timeout=2m
   kubectl -n monitoring get pvc prometheus-fleet-ingest-db-prometheus-fleet-ingest-0 \
     -o jsonpath='{.spec.storageClassName} {.spec.volumeName}{"\n"}'
   ```

   The output must be `longhorn` and the value of `NEW_PV`.

Rollback: before sub-step 5, see "Rollback, case A". From sub-step 5, see
"Rollback, case B".

### Step 7. Start Prometheus

1. Unpause the Prometheus CR. The operator sets the StatefulSet to 1
   replica.

   ```bash
   kubectl -n monitoring patch prometheus fleet-ingest --type merge -p '{"spec":{"paused":false}}'
   kubectl -n monitoring wait --for=jsonpath='{.status.readyReplicas}'=1 \
     statefulset/prometheus-fleet-ingest --timeout=15m
   ```

2. The stop ends here. Record the time. If the stop lasted more than 1
   hour, expect a gap. See "The writers buffer during the stop".
3. In the second shell, open the port-forward again:

   ```bash
   kubectl -n monitoring port-forward pod/prometheus-fleet-ingest-0 19090:9090
   ```

Rollback: see "Rollback, case B". Flux is still suspended.

### Step 8. Do the checks

Do all of these checks. If one check fails, do "Rollback, case B". Do not
go to step 10.

1. Make sure that the pod uses the PVC, and that the PVC uses the Longhorn
   PV:

   ```bash
   kubectl -n monitoring get pod prometheus-fleet-ingest-0 -o wide
   kubectl -n monitoring get pod prometheus-fleet-ingest-0 \
     -o jsonpath='{.spec.volumes[?(@.name=="prometheus-fleet-ingest-db")].persistentVolumeClaim.claimName}{"\n"}'
   kubectl -n monitoring get pvc prometheus-fleet-ingest-db-prometheus-fleet-ingest-0 \
     -o jsonpath='{.spec.storageClassName} {.spec.volumeName}{"\n"}'
   ```

   The pod must be `Running` with `2/2` ready. The claim name must be
   `prometheus-fleet-ingest-db-prometheus-fleet-ingest-0`. The PVC must show
   `longhorn` and the value of `NEW_PV`. The pod can run on any node.
2. Make sure that the Longhorn volume is attached and healthy:

   ```bash
   kubectl -n longhorn-system get volumes.longhorn.io "$NEW_PV" \
     -o jsonpath='{.status.state} {.status.robustness}{"\n"}'
   ```

   The output must be `attached healthy`. A rebuild can show `degraded` for
   some minutes. Wait until it shows `healthy`.
3. Make sure that the data from 45 days ago is there:

   ```bash
   echo "now: $(fleet_count "$T_OLD")  before: $BASELINE_OLD"
   ```

   The two values must be equal.
4. Make sure that the data from 10 minutes before the stop is there:

   ```bash
   echo "now: $(fleet_count "$T_HEAD")  before: $BASELINE_HEAD"
   ```

   The first value must be equal to or more than the second value. A late
   sample from a writer can add a series.
5. Make sure that new samples arrive. This check needs a device that runs
   Alloy and is online, for example the machine that you use. Wait 5
   minutes after step 7. Then count the series with a sample in the last 5
   minutes:

   ```bash
   curl -fsS http://127.0.0.1:19090/api/v1/query \
     --data-urlencode 'query=count({__name__=~".+"})' \
     | jq -r '.data.result[0].value[1] // "NO DATA"'
   ```

   The output must be a number. If it is `NO DATA`, make sure that a
   device is online. Then do this check again. `NO DATA` with no device
   online is not a failure.
6. Read the rejected samples since the start:

   ```bash
   curl -fsS http://127.0.0.1:19090/metrics | grep '^prometheus_tsdb_out_of_bound_samples_total'
   ```

   The counter starts at 0 with the pod. A value much more than 0 after a
   short stop is not expected. If you see one, record it in #4388.
7. Make sure that the WAL replay found no corruption:

   ```bash
   curl -fsS http://127.0.0.1:19090/metrics | grep '^prometheus_tsdb_wal_corruptions_total '
   ```

   The value must be `0`. Longhorn can corrupt a Prometheus WAL (#3045).
   No alert watches the TSDB of this instance, so read this counter here.
   Step 10.1 reads the checkpoint counters later.

### Step 9. Resume Flux

1. Resume the Flux Kustomization:

   ```bash
   flux resume kustomization cluster-apps-prometheus-fleet-ingest
   ```

2. Make sure that Flux did not restart the pod. Git holds the same state
   as the cluster since step 1.

   ```bash
   kubectl -n monitoring get pod prometheus-fleet-ingest-0
   ```

   The `AGE` must count from step 7, and `RESTARTS` must be `0`.

Rollback: see "Rollback, case B". Do step B.1 first, because Flux runs.

### Step 10. Delete the `local-path` volume

CAUTION: Do this step only after every check of step 8 passes. This step
deletes the old copy of the data. After this step, no rollback to the
`local-path` volume is possible.

Do this step before step 6 of #3760. The local-path provisioner needs
node0 to delete the directory.

1. Make sure that the first WAL checkpoint on the Longhorn volume is
   complete. In #3045, a corrupt WAL segment showed only when the
   checkpoint read it. On 2026-12-11, the instance made a checkpoint about
   every 6 hours. So wait some hours after step 7. If the port-forward
   stopped, open it again (step 7.3).

   ```bash
   curl -fsS http://127.0.0.1:19090/metrics \
     | grep -E '^prometheus_tsdb_(checkpoint_creations_total|checkpoint_creations_failed_total|compactions_failed_total) '
   ```

   `prometheus_tsdb_checkpoint_creations_total` must be `1` or more. The
   two failure counters must be `0`. If a failure counter is more than
   `0`, do not continue. Do "Rollback, case B". The rollback loses the
   samples since step 7.
2. Set the reclaim policy of the Longhorn PV back to `Delete`, the policy
   of the StorageClass:

   ```bash
   kubectl patch pv "$NEW_PV" -p '{"spec":{"persistentVolumeReclaimPolicy":"Delete"}}'
   ```

3. Set the reclaim policy of the `local-path` PV to `Delete`. The
   local-path provisioner then deletes the directory on node0 and the PV.

   ```bash
   kubectl patch pv "$OLD_PV" -p '{"spec":{"persistentVolumeReclaimPolicy":"Delete"}}'
   kubectl wait --for=delete pv/"$OLD_PV" --timeout=5m
   ```

4. Make sure that no `local-path` volume of fleet-ingest is left:

   ```bash
   kubectl get pv -o json | jq -r '.items[]
     | select(.spec.storageClassName == "local-path")
     | .metadata.name + " " + .spec.claimRef.namespace + "/" + .spec.claimRef.name'
   ```

   The output must not show `prometheus-fleet-ingest`.

## Rollback

Each rollback starts Prometheus on the `local-path` volume. Select the case
from the state of the PVC with the expected name:

```bash
kubectl -n monitoring get pvc prometheus-fleet-ingest-db-prometheus-fleet-ingest-0 \
  -o jsonpath='{.spec.volumeName}{"\n"}'
```

- If the output is the value of `OLD_PV`, do case A.
- If the output is the value of `NEW_PV`, or the PVC does not exist, do
  case B.

### Rollback, case A: the old PVC exists

1. If the copy pod exists, delete it:

   ```bash
   kubectl -n monitoring delete pod fleet-ingest-tsdb-copy --ignore-not-found
   ```

2. Unpause the CR, and wait until the pod is ready:

   ```bash
   kubectl -n monitoring patch prometheus fleet-ingest --type merge -p '{"spec":{"paused":false}}'
   kubectl -n monitoring wait --for=jsonpath='{.status.readyReplicas}'=1 \
     statefulset/prometheus-fleet-ingest --timeout=15m
   ```

3. Open the port-forward again (step 7.3). Then do step 8.3. The two
   values must be equal.
4. Resume Flux:

   ```bash
   flux resume kustomization cluster-apps-prometheus-fleet-ingest
   ```

5. Delete the Longhorn volume. If the temporary PVC exists, delete it.
   Otherwise, set the reclaim policy of `NEW_PV` to `Delete`.

   ```bash
   kubectl -n monitoring delete pvc fleet-ingest-tsdb-longhorn --ignore-not-found
   kubectl patch pv "$NEW_PV" -p '{"spec":{"persistentVolumeReclaimPolicy":"Delete"}}'
   ```

   If `NEW_PV` is already gone, the second command fails with `NotFound`.
   That is the expected result.

### Rollback, case B: the old PVC is deleted

This case loses the samples that Prometheus wrote to the Longhorn volume
after step 7. The writers do not send them again.

1. Suspend Flux, pause the CR, and stop the pod. Use step 4, sub-steps 2
   to 5.
2. If a PVC with the expected name exists, delete it. Its PV has the
   reclaim policy `Retain`, so Longhorn keeps the volume.

   ```bash
   kubectl -n monitoring delete pvc prometheus-fleet-ingest-db-prometheus-fleet-ingest-0 \
     --ignore-not-found
   ```

3. Keep the `local-path` PV for a PVC with the expected name. Its
   `claimRef` already holds the name. The patch deletes the `uid` of the
   old PVC.

   ```bash
   kubectl patch pv "$OLD_PV" --type merge \
     -p '{"spec":{"claimRef":{"uid":null,"resourceVersion":null}}}'
   kubectl wait --for=jsonpath='{.status.phase}'=Available pv/"$OLD_PV" --timeout=2m
   ```

4. Create the PVC with the expected name on the `local-path` PV:

   ```bash
   kubectl create -f - <<EOF
   apiVersion: v1
   kind: PersistentVolumeClaim
   metadata:
     name: prometheus-fleet-ingest-db-prometheus-fleet-ingest-0
     namespace: monitoring
     labels:
       app.kubernetes.io/instance: fleet-ingest
       app.kubernetes.io/managed-by: prometheus-operator
       app.kubernetes.io/name: prometheus
       operator.prometheus.io/name: fleet-ingest
       operator.prometheus.io/shard: "0"
       prometheus: fleet-ingest
   spec:
     storageClassName: local-path
     volumeName: ${OLD_PV}
     accessModes: [ReadWriteOnce]
     resources:
       requests:
         storage: 10Gi
   EOF
   kubectl -n monitoring wait --for=jsonpath='{.status.phase}'=Bound \
     pvc/prometheus-fleet-ingest-db-prometheus-fleet-ingest-0 --timeout=2m
   ```

5. Unpause the CR, and wait until the pod is ready. Use case A, sub-step 2.
   The pod runs on node0, because the `local-path` PV is on node0.
6. Open the port-forward again (step 7.3). Then do step 8.3. The two
   values must be equal.
7. Resume Flux:

   ```bash
   flux resume kustomization cluster-apps-prometheus-fleet-ingest
   ```

8. Revert the change of `storageClassName` in `prometheus.yaml`, so that
   the template uses `local-path` again. The operator creates the
   StatefulSet again, and the pod starts again on the same PVC.
9. Keep the Longhorn volume until you know the cause of the failure. Then
   set the reclaim policy of `NEW_PV` to `Delete`, and Longhorn deletes the
   volume. If `NEW_PV` is `Available` (a rollback between steps 6.6 and
   6.7), the policy has no effect. In that case, delete the PV:

   ```bash
   kubectl delete pv "$NEW_PV"
   kubectl -n longhorn-system get volumes.longhorn.io "$NEW_PV"
   ```

   If the Longhorn volume still exists, delete it in the Longhorn UI.

## References

- #4388: the decision and the acceptance criteria. The pull request holds
  the source references for each fact in "How the parts behave".
- #3760: the move of every node to NixOS. Step 6 formats node0.
- `kubernetes/cluster0/apps/monitoring/prometheus-fleet-ingest/app/prometheus.yaml`:
  the reason for the storage class.
