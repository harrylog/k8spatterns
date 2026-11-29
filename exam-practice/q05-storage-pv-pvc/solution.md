# Solution — Question 5 (PersistentVolume / PersistentVolumeClaim)

> Inspired by the **Stateful Service** pattern (Kubernetes Patterns, ch. 12,
> `behavioral/StatefulService/`). Its `pvs.yml` creates hand-made hostPath
> PersistentVolumes for an app to claim, which is the *static provisioning* used
> here. Key idea from the chapter: the state lives in the volume, not in the
> Pod, so a Pod can be replaced without losing data.

---

## 1. Understanding the problem

### Who does what

```
  Cluster admin                      Developer                 Pod
┌───────────────────────┐   bind  ┌──────────────────────┐   mount  ┌──────────────┐
│ PersistentVolume (PV) │◀───────▶│ PersistentVolume-    │◀─────────│ volumes:     │
│ cluster-scoped        │  1 : 1  │ Claim (PVC)          │ claimName│  pvc: ...    │
│ "real storage":       │         │ namespaced           │          │ volumeMounts │
│  hostPath, NFS, CSI…  │         │ "I need 500Mi RWO    │          │  /var/ledger │
│ capacity, accessModes │         │  of class manual"    │          └──────────────┘
│ reclaimPolicy, class  │         └──────────────────────┘
└───────────────────────┘
```

- A **PV** is cluster-scoped (no namespace). A **PVC** lives in a namespace.
- A PV and a PVC are bound **one to one**. A 1Gi PV bound to a 500Mi claim is
  used up completely; the extra 500Mi is not shared.
- A Pod that uses an **unbound** PVC is not scheduled. It stays `Pending`, and
  `kubectl describe pod` shows `pod has unbound immediate PersistentVolumeClaims`.

### How the binder chooses a PV

For every unbound PVC, the PV controller looks for a PV that matches **all** of these:

| PVC field | PV must… |
|---|---|
| `storageClassName` | have the **same** class (`""` matches only PVs with no class) |
| `accessModes` | include every requested mode |
| `resources.requests.storage` | have capacity **≥** the request |
| `selector` (optional) | have matching labels |
| `volumeName` (optional) | have exactly that name |

Among the PVs that match, it picks the **smallest** one. That's the trap in
this task:

```
PVC request: 500Mi, RWO, class manual   (no volumeName / selector)

   archive-pv   512Mi  RWO  manual   ◀── smallest match → WINS  ✗
   ledger-pv    1Gi    RWO  manual        also matches, but bigger
```

If you only fix the access mode, the claim binds to `archive-pv`, the
decoy. The task says *Bound to `ledger-pv`*, so you have to **pin** the
claim: use `spec.volumeName: ledger-pv`, or a label on the PV plus a
`spec.selector` on the PVC.

### What's wrong with the existing claim

```bash
kubectl -n titan get pvc ledger-data -o yaml
```

```yaml
spec:
  accessModes:
  - ReadWriteMany        # ✗ the task wants ReadWriteOnce; no PV offers RWX anyway
  resources:
    requests:
      storage: 500Mi
  storageClassName: manual
```

`kubectl describe pvc` shows `storageclass.storage.k8s.io "manual" not found`.
That's not the problem: `manual` is just a label that pairs PVs and PVCs.
With no StorageClass object called `manual`, nothing is provisioned
dynamically, so binding only works with a PV you create yourself, which is
exactly what *static provisioning* means. (The task also forbids creating a
StorageClass.)

### PVC spec is (almost) immutable

You **cannot** `kubectl edit` the access mode, class, selector or volumeName
of an existing PVC:

```
The PersistentVolumeClaim "ledger-data" is invalid: spec: Forbidden:
spec is immutable after creation except resources.requests and
volumeAttributesClassName for bound claims
```

So the fix is **delete and recreate** the PVC with the same name. That's
safe here: the claim was never bound, so there's no data to lose.

> The `kubernetes.io/pvc-protection` finalizer blocks deleting a PVC only
> while a **running** (scheduled) Pod uses it. Our Pod is `Pending` and
> unscheduled, so the delete returns immediately. If it hangs on a real
> cluster, scale the Deployment to 0 first. (Here you aren't allowed to
> modify the Deployment, and you don't need to.)

### Reclaim policy

| `persistentVolumeReclaimPolicy` | When the PVC is deleted |
|---|---|
| `Retain` | PV becomes `Released`; the data stays; an admin must clean it up manually. |
| `Delete` | PV and the underlying storage are deleted (the default for dynamic provisioning). |
| `Recycle` | deprecated, don't use. |

A `Released` PV is **not** reused automatically, even by a new PVC with the
same name: its `claimRef` still holds the old PVC's UID. See *Common mistakes*.

---

## 2. The solution

### Step 1: the PersistentVolume

There's no `kubectl create pv`, so write the YAML (copy the hostPath example
from the docs page *Configure a Pod to Use a PersistentVolume for Storage*):

```bash
vim ledger-pv.yaml
```

```yaml
apiVersion: v1
kind: PersistentVolume
metadata:
  name: ledger-pv                 # no namespace: PVs are cluster-scoped
spec:
  capacity:
    storage: 1Gi
  accessModes:
  - ReadWriteOnce
  persistentVolumeReclaimPolicy: Retain
  storageClassName: manual
  hostPath:
    path: /srv/titan/ledger
    type: DirectoryOrCreate       # optional; creates the dir on the node if missing
```

```bash
kubectl apply -f ledger-pv.yaml
kubectl get pv ledger-pv          # STATUS Available, CLAIM empty
```

### Step 2: recreate the PVC, pinned to ledger-pv

Back it up first (this habit saves you on the exam), then delete it:

```bash
kubectl -n titan get pvc ledger-data -o yaml > ledger-data-backup.yaml
kubectl -n titan delete pvc ledger-data
```

```bash
vim ledger-data.yaml
```

```yaml
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: ledger-data
  namespace: titan
spec:
  storageClassName: manual
  volumeName: ledger-pv           # ← pins the claim to this exact PV
  accessModes:
  - ReadWriteOnce                 # was ReadWriteMany
  resources:
    requests:
      storage: 500Mi
```

`volumeName` sits directly under `spec:`, at the same two-space indentation
as `accessModes:` and `storageClassName:`.

```bash
kubectl apply -f ledger-data.yaml
kubectl -n titan get pvc ledger-data -w    # Pending → Bound (can take ~15 s)
```

```
NAME          STATUS   VOLUME      CAPACITY   ACCESS MODES   STORAGECLASS
ledger-data   Bound    ledger-pv   1Gi        RWO            manual
```

CAPACITY shows **1Gi**, not 500Mi: a claim always gets the whole PV.

### Step 3: verify the Pod and the persistence

You don't need to touch the Deployment. The `Pending` Pod gets scheduled on
its own as soon as its claim is bound.

```bash
kubectl -n titan get pod -l app=ledger                     # Running
POD=$(kubectl -n titan get pod -l app=ledger -o name)
kubectl -n titan exec $POD -- cat /var/ledger/ledger.log   # "start …" + "tick" lines

kubectl -n titan delete $POD
kubectl -n titan get pod -l app=ledger -w                  # new Pod Running
POD=$(kubectl -n titan get pod -l app=ledger -o name)
kubectl -n titan exec $POD -- grep start /var/ledger/ledger.log   # TWO start lines
```

Two `start` lines from two different Pod names prove the data survived
the Pod. Also check the decoy:

```bash
kubectl get pv            # archive-pv still Available, ledger-pv Bound titan/ledger-data
```

---

## 3. Why

- **`volumeName` (or a selector)**: without it the binder picks the smallest
  matching PV, which is `archive-pv`. Pinning is the only way to guarantee
  "Bound to `ledger-pv`".
- **`storageClassName: manual` on both sides**: classes must match exactly. If
  you leave it out of the PVC, the **default** StorageClass (`local-path` on
  k3s) gets injected and a brand new dynamic volume is provisioned. The claim
  ends up `Bound`, but to `pvc-<uid>`, not `ledger-pv`.
- **Delete and recreate**: the PVC spec is immutable, and patching is
  rejected.
- **`Retain`**: required by the task. In real life you use it for data you
  can't afford to lose when someone deletes a claim by accident.
- **`hostPath`**: fine for a single-node cluster or an exam, but the data is
  tied to **one node**. On a multi-node cluster a rescheduled Pod could land
  on another node and see an empty directory. In production you'd use a
  `local` PV with `nodeAffinity`, or network/CSI storage.

---

## 4. Other ways to solve it

### a) Label selector instead of volumeName

```yaml
# on the PV
metadata:
  name: ledger-pv
  labels:
    app: ledger
---
# on the PVC
spec:
  storageClassName: manual
  selector:
    matchLabels:
      app: ledger
  accessModes:
  - ReadWriteOnce
  resources:
    requests:
      storage: 500Mi
```

✅ Valid (verify accepts it). It's more flexible when several PVs form a pool,
but it's more typing than `volumeName` and you have to label the PV.

### b) Pre-bind from the PV side (`claimRef`)

```yaml
# in the PV spec
spec:
  claimRef:
    namespace: titan
    name: ledger-data
```

✅ Valid. It reserves the PV for that claim, so no other PVC can take it.
You still have to recreate the PVC with RWO. Use it when the admin wants to
reserve storage for a specific team. The binding is final once both sides
agree.

### c) Only fix the access mode (no pinning)

❌ Binds to `archive-pv` (smallest match). It breaks the task and the decoy.

### d) Make archive-pv unusable (e.g. change its class)

❌ Forbidden: "Do not modify archive-pv".

### e) Drop `storageClassName` and let `local-path` provision

❌ The claim is `Bound`, but to a dynamic `pvc-…` volume, not `ledger-pv`.

### f) Change the Deployment to use another claim or an emptyDir

❌ Forbidden ("Do not modify the Deployment"). And `emptyDir` is wiped when
the Pod goes away, so the data wouldn't survive deletion.

| Approach | Bound to ledger-pv | archive-pv untouched | Valid |
|---|---|---|---|
| `volumeName: ledger-pv` | ✅ | ✅ | ✅ (fastest) |
| PV label + PVC `selector` | ✅ | ✅ | ✅ |
| PV `claimRef` | ✅ | ✅ | ✅ |
| Fix access mode only | ❌ binds archive-pv | ❌ | ❌ |
| Omit storageClassName | ❌ dynamic PV | ✅ | ❌ |
| Edit Deployment / emptyDir | — | ✅ | ❌ |

---

## 5. Common mistakes

1. **Only fixing `accessModes`.** The binder takes the 512Mi decoy. Always
   check the `VOLUME` column of `kubectl get pvc`, not just `STATUS`.
2. **Trying `kubectl edit pvc`.** It's rejected as immutable. vim saves a copy
   to `/tmp/kubectl-edit-*.yaml`; delete the PVC and `kubectl apply -f` that
   file after fixing it.
3. **Putting `namespace:` on the PV.** It's ignored for cluster-scoped
   objects, but it shows you mixed up the two resources.
4. **Getting the binding wrong, deleting the PVC and retrying.** With
   `Retain`, the PV goes to `Released` and won't bind again. Its `claimRef`
   still holds the old UID. Fix it with:
   ```bash
   kubectl patch pv archive-pv --type=json -p='[{"op":"remove","path":"/spec/claimRef"}]'
   ```
   (Here that would also be needed to put `archive-pv` back to `Available`.)
5. **Leaving out `storageClassName` on the PVC.** The default class
   (`local-path`) gets injected. To ask for "no class", set
   `storageClassName: ""` explicitly, but then the PV must have no class too.
6. **Expecting the PVC to show 500Mi.** Bound capacity is the PV's capacity
   (1Gi).
7. **Writing `1G` instead of `1Gi`.** `1G` = 10⁹ bytes and `1Gi` = 2³⁰ bytes.
   Use the unit the task gives.

---

## 6. Docs to bookmark

- Persistent Volumes (binding, reclaim, access modes):
  https://kubernetes.io/docs/concepts/storage/persistent-volumes/
- Reserving a PV (`volumeName` / `claimRef`):
  https://kubernetes.io/docs/concepts/storage/persistent-volumes/#reserving-a-persistentvolume
- Configure a Pod to Use a PersistentVolume (hostPath PV/PVC YAML to copy):
  https://kubernetes.io/docs/tasks/configure-pod-container/configure-persistent-volume-storage/
- Change the reclaim policy of a PV:
  https://kubernetes.io/docs/tasks/administer-cluster/change-pv-reclaim-policy/
- hostPath volume types:
  https://kubernetes.io/docs/concepts/storage/volumes/#hostpath
