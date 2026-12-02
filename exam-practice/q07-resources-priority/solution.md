# Solution — Question 7 (LimitRange, ResourceQuota, PriorityClass)

> Inspired by the **Predictable Demands** pattern (Kubernetes Patterns, ch. 2,
> `foundational/ch2_PredictableDemands/`, see `pod-with-priority-class.yml`).
> The chapter's message: every container should *declare* what it needs
> (requests/limits), platform admins *bound* those declarations per namespace
> with LimitRange and ResourceQuota, and PriorityClass decides who wins when
> capacity runs out.

**The killer.sh twist:** Parts 2 and 3 are each easy on their own. Done as two
separate edits, the second rollout **deadlocks on the quota**. Read section 1.4
before you solve it, or after you get stuck.

---

## 1. Understanding the problem

### 1.1 Where each check happens

```
kubectl apply Deployment
        │
        ▼
Deployment controller ──creates──▶ ReplicaSet ──creates Pod──▶ API server admission
                                                                 │
                    ┌────────────────────────────────────────────┤
                    ▼                                            ▼
   ① LimitRanger (per CONTAINER)                ② ResourceQuota (per NAMESPACE, sum)
   - fills in default requests/limits            - adds the new Pod to "used"
     for containers that have none               - rejects if used + new > hard
   - rejects if a container is above max/below min
                    │                                            │
                    └──────────── both OK ───────────────────────┘
                                         ▼
                              ③ Priority admission
                              - priorityClassName → spec.priority (int)
                                         ▼
                                Pod stored → scheduler
```

Both ① and ② reject **at creation time**. The Pod is never stored, so
`kubectl get pods` shows **nothing**, not even `Pending`. The error only shows
up as a `FailedCreate` event on the **ReplicaSet**. That's the most important
troubleshooting habit for this question:

```bash
kubectl -n amalthea get deploy,rs,pod
kubectl -n amalthea describe rs -l app=ingest | grep -A3 Events
kubectl -n amalthea get events --field-selector reason=FailedCreate
```

### 1.2 Before: the broken state

```
NAME                       READY   UP-TO-DATE   AVAILABLE
deployment.apps/ingest     0/3     0            0
deployment.apps/reporter   1/1     1            1

NAME                                  DESIRED   CURRENT   READY
replicaset.apps/ingest-76bdcdcfd6     3         0         0     ← wants 3, has 0

NAME                            READY   STATUS
pod/reporter-557d47b67d-lk8fr   1/1     Running             ← no ingest Pods at all
```

```
Error creating: pods "ingest-76bdcdcfd6-zh4sn" is forbidden:
  maximum memory usage per Container is 512Mi, but limit is 1Gi
```

"maximum … per Container" is the wording of the **LimitRange** admission
plugin (the quota plugin always says `exceeded quota: <name>`). Find the name:

```bash
kubectl -n amalthea get limitrange,resourcequota
kubectl -n amalthea describe limitrange amalthea-limits
```

```
Type        Resource  Min  Max    Default Request  Default Limit
----        --------  ---  ---    ---------------  -------------
Container   cpu       -    -      50m              -
Container   memory    -    512Mi  64Mi             128Mi
```

So Part 1 is `LimitRange/amalthea-limits`. The ResourceQuota is the decoy
here: it isn't what blocks the *first* creation.

### 1.3 The defaults that LimitRange injects

The `metrics` container has **no** `resources`. LimitRange fills them in at
admission time, so the stored Pod has:

| container | cpu request | mem request | mem limit | source |
|---|---|---|---|---|
| ingest (after fix) | 100m | 256Mi | 512Mi | your spec |
| metrics | 50m | 64Mi | 128Mi | LimitRange `defaultRequest` / `default` |
| **per ingest Pod** | **150m** | **320Mi** | **640Mi** | |
| reporter Pod | 50m | 64Mi | 128Mi | LimitRange defaults |

> Why must every container have requests? Because the quota sets
> `requests.cpu`, `requests.memory` and `limits.memory`. With such a quota,
> **every** new Pod must specify those values (or get them from a LimitRange),
> otherwise it's rejected with `must specify limits.memory…`. That's why
> admins pair quotas with a LimitRange.

### 1.4 The quota arithmetic: why a second rollout deadlocks

```
ResourceQuota amalthea-quota   hard: pods 6, requests.cpu 1, requests.memory 1280Mi, limits.memory 2Gi

After Part 2 (3 ingest + 1 reporter):
  limits.memory   = 3 × 640Mi + 128Mi = 2048Mi  = 2Gi   ← exactly FULL
  requests.memory = 3 × 320Mi +  64Mi = 1024Mi  of 1280Mi
```

Now you add `priorityClassName` (Part 3). That changes the Pod template →
**new rollout**. The default strategy is `RollingUpdate` with `maxSurge: 25%`
and `maxUnavailable: 25%`. For 3 replicas that rounds to **surge = 1** (rounded
up) and **unavailable = 0** (rounded down):

```
Step 1: create 1 NEW Pod first (surge)  → needs +640Mi limits → 2688Mi > 2Gi → FORBIDDEN by quota
Step 2: kill an OLD Pod                  → not allowed: maxUnavailable = 0
        ⇒ nothing moves, forever
```

What you see then. It looks healthy if you only check READY:

```
NAME     READY   UP-TO-DATE   AVAILABLE
ingest   3/3     0            3            ← UP-TO-DATE 0 = no Pod has the new template

Error creating: pods "ingest-796797684f-zfv9s" is forbidden: exceeded quota: amalthea-quota,
  requested: limits.memory=640Mi,requests.memory=320Mi, used: limits.memory=2Gi, …
```

`kubectl rollout status` just waits (and eventually times out after
`progressDeadlineSeconds`, 10 min). The running Pods are the **old** ones, with
no PriorityClass, so Part 3 isn't done.

> Why was Part 2 not affected? When you fixed the resources there were **0**
> old Pods (they never got created), so there was nothing to surge on top of.

---

## 2. The solution

### Part 1: the blocker

```bash
kubectl -n amalthea get events --field-selector reason=FailedCreate -o custom-columns=MSG:.message | tail -1
kubectl -n amalthea get limitrange
cd ~/Downloads/k8s\ books/k8spatterns/exam-practice/q07-resources-priority   # work from the question folder
echo "LimitRange/amalthea-limits" > course/7/blocker
cat course/7/blocker
```

### Part 3 first: create the PriorityClass

The PriorityClass must exist **before** a Pod references it, otherwise Pod
creation is rejected with `no PriorityClass with name amalthea-high was found`.

**Imperative:**

```bash
kubectl create priorityclass amalthea-high --value=100000 \
  --preemption-policy=Never --description="Amalthea ingest, never preempts"
# --global-default defaults to false; leave it out
```

**Declarative:**

```yaml
apiVersion: scheduling.k8s.io/v1
kind: PriorityClass
metadata:
  name: amalthea-high          # cluster-scoped: no namespace
value: 100000
globalDefault: false
preemptionPolicy: Never
description: "Amalthea ingest, never preempts"
```

```bash
kubectl apply -f amalthea-high.yaml
kubectl get priorityclass amalthea-high
# NAME            VALUE    GLOBAL-DEFAULT   AGE   PREEMPTIONPOLICY
# amalthea-high   100000   false            3s    Never
```

### Parts 2 + 3 together: one edit, one rollout (recommended)

Changing resources **and** `priorityClassName` in a single edit means a
single rollout that starts from 0 running Pods, so nothing can deadlock.

**Imperative** (two quick commands while the rollout is paused, giving a
single rollout):

```bash
kubectl -n amalthea rollout pause deploy ingest
kubectl -n amalthea set resources deploy ingest -c ingest \
  --requests=cpu=100m,memory=256Mi --limits=memory=512Mi
kubectl -n amalthea patch deploy ingest \
  -p '{"spec":{"template":{"spec":{"priorityClassName":"amalthea-high"}}}}'
kubectl -n amalthea rollout resume deploy ingest
```

> `-c ingest` is essential: without it `set resources` changes **all**
> containers, including `metrics`, which the Note forbids.

**Declarative** (`kubectl -n amalthea edit deploy ingest`): the complete
`spec.template.spec` afterwards. Fields the API server added
(`terminationMessagePath`, `dnsPolicy`, …) stay where they are.

```yaml
  template:
    metadata:
      labels:
        app: ingest
    spec:
      priorityClassName: amalthea-high          # ← NEW: directly under template.spec (6 spaces)
      containers:
      - name: ingest
        image: busybox:stable
        command:
        - sh
        - -c
        - trap 'exit 0' TERM; while true; do echo ingest batch $(date +%T); sleep 10 & wait $!; done
        resources:                              # ← CHANGED
          requests:
            cpu: 100m
            memory: 256Mi
          limits:
            memory: 512Mi
      - name: metrics                           # untouched, no resources
        image: busybox:stable
        command:
        - sh
        - -c
        - trap 'exit 0' TERM; while true; do sleep 60 & wait $!; done
```

vim: `/resources` jumps to the block; `/^    spec:` finds `template.spec`,
then `o` and type `priorityClassName: amalthea-high` at the same indentation
as `containers:`.

### If you already got stuck (two separate edits)

Pick one of these. All of them are allowed, since none touch replicas,
commands, the `metrics` container or the quota:

```bash
# a) Recreate: delete all old Pods first, then create new ones (4 s in testing)
kubectl -n amalthea patch deploy ingest --type=json \
  -p='[{"op":"replace","path":"/spec/strategy","value":{"type":"Recreate"}}]'

# b) Roll without surge: kill one old Pod, then create one new Pod, and so on
kubectl -n amalthea patch deploy ingest \
  -p '{"spec":{"strategy":{"rollingUpdate":{"maxSurge":0,"maxUnavailable":1}}}}'
```

With (b) the rollout continues, but it was **slow** in testing (about 2 min):
the stuck ReplicaSet had backed off after many `FailedCreate` errors and
retries at growing intervals. `Recreate` scales the ReplicaSets directly and
finished in 4 s. Either way, verify afterwards:

```bash
kubectl -n amalthea get deploy ingest     # UP-TO-DATE must be 3, not just READY
```

### Part 4: pods.sh

```bash
cat > course/7/pods.sh <<'EOF2'
kubectl -n amalthea get pod -o custom-columns=NAME:.metadata.name,PRIORITY_CLASS:.spec.priorityClassName,MEM_REQUEST:.spec.containers[0].resources.requests.memory
EOF2
bash course/7/pods.sh
```

```
NAME                      PRIORITY_CLASS   MEM_REQUEST
ingest-796797684f-lx9m4   amalthea-high    256Mi
ingest-796797684f-twbjf   amalthea-high    256Mi
ingest-796797684f-z4j8l   amalthea-high    256Mi
reporter-557d47b67d-lk8fr <none>           64Mi       ← default injected by LimitRange
```

- `-n amalthea` **inside** the script, because the Note says it must work
  regardless of your context's namespace.
- `custom-columns=HEADER:jsonpath,…`, no spaces after the commas.
  `[0]` = first container.
- `<none>` is what custom-columns prints for a missing field (reporter has no
  PriorityClass).
- Find the field paths with `kubectl explain pod.spec.priorityClassName` and
  `kubectl explain pod.spec.containers.resources`.

---

## 3. After: check that everything works

```bash
cat course/7/blocker                                   # LimitRange/amalthea-limits
kubectl get priorityclass amalthea-high
kubectl -n amalthea get deploy ingest                  # READY 3/3  UP-TO-DATE 3
kubectl -n amalthea get rs -l app=ingest               # only the newest RS has pods
kubectl -n amalthea get pod -l app=ingest \
  -o custom-columns=NAME:.metadata.name,PRIO:.spec.priority,PC:.spec.priorityClassName,PREEMPT:.spec.preemptionPolicy
# every row: 100000  amalthea-high  Never
kubectl -n amalthea describe quota amalthea-quota      # limits.memory 2Gi/2Gi: full, but fine
bash course/7/pods.sh
./verify.sh
```

---

## 4. Why

- **LimitRange vs ResourceQuota.** LimitRange = rules per container/Pod
  (min/max, defaults). ResourceQuota = the namespace's total budget. The first
  error ("per Container") came from the LimitRange; the second (only if you
  roll twice) from the quota.
- **Why 512Mi limit is allowed but 1Gi is not.** `max.memory: 512Mi` compares
  against the **limit**. `512Mi` equals the max, which is allowed.
- **`preemptionPolicy: Never`.** These Pods are placed ahead of
  lower-priority Pods in the scheduling queue, but never evict anyone to make
  room. That's useful for important-but-not-critical batch work.
- **`globalDefault: false`.** Only one PriorityClass may be the global default.
  It applies to every new Pod without a `priorityClassName`, cluster-wide, so
  setting it would change the `reporter` Pods and every other namespace.
- **PriorityClass before the Deployment change.** Priority admission rejects
  Pods that reference an unknown class.
- **One rollout.** A full quota leaves no room for `maxSurge`. Planning
  changes so they land in a single rollout is a habit worth having on clusters
  with tight quotas.

---

## 5. Other ways to solve it

| Approach | Valid? | Notes |
|---|---|---|
| One edit (resources + priorityClassName), or `rollout pause`/`resume` | ✅ best | single rollout from 0 Pods, no deadlock |
| Two edits, then `strategy: Recreate` | ✅ | brief downtime; fast recovery |
| Two edits, then `maxSurge: 0, maxUnavailable: 1` | ✅ | slow to recover due to ReplicaSet backoff |
| Two edits, then `kubectl -n amalthea delete pod -l app=ingest` | ⚠️ | the **old** RS recreates its Pods and may win the race for the freed quota |
| Scale to 0 and back to 3 | ⚠️ | ends at 3 replicas, but the Note says don't change replicas, so avoid it |
| Raise LimitRange max / quota | ❌ | forbidden by the Note |
| `kubectl set resources` without `-c ingest` | ❌ | also changes `metrics` |
| Limit 512Mi, no request | ❌ | request then defaults to the limit (512Mi), not 256Mi |
| `globalDefault: true` | ❌ | task forbids it, and it affects the whole cluster |
| `-o custom-columns` without `-n amalthea` in pods.sh | ❌ | depends on the context namespace |

---

## 6. Common mistakes

1. **Looking only at `kubectl get pods`.** Admission rejections never create a
   Pod. Look at the **ReplicaSet** events.
2. **Writing `ResourceQuota/amalthea-quota` in Part 1.** Read the exact error
   message: "per Container" means LimitRange.
3. **Trusting `READY 3/3`.** In the deadlock, the three ready Pods are the old
   ones. Check `UP-TO-DATE`, or `.spec.priority` on the Pods.
4. **`set resources` without `-c`.** It hits every container.
5. **Creating the Deployment change before the PriorityClass.** It gives
   `FailedCreate: no PriorityClass with name …`.
6. **Putting `priorityClassName` under `containers[]`.** It's a **Pod**-level
   field (`spec.template.spec.priorityClassName`).
7. **`--value 100000` on the wrong object.** `value` is a top-level field of
   PriorityClass, not under `spec:` (PriorityClass has no `spec`).
8. **Units.** `256M` ≠ `256Mi`; LimitRange and quota compare exact bytes.

### Exam tips

- `kubectl create priorityclass -h` and `kubectl set resources -h` print
  ready-made examples; faster than the docs.
- `kubectl describe quota` shows used/hard live: check it **before** a rollout
  on a namespace with quotas.
- `kubectl rollout pause` / `resume` turns several imperative changes into one
  rollout.
- killer.sh and the real exam love "write X into /opt/course/N/file" (here:
  `course/7/…` relative to the question folder, no leading `/`). Always
  `cat` the file afterwards. Wrong path or extra text = 0 points.

---

## 7. Docs to bookmark

- Limit Ranges: https://kubernetes.io/docs/concepts/policy/limit-range/
- Resource Quotas: https://kubernetes.io/docs/concepts/policy/resource-quotas/
- Configure default memory requests/limits for a namespace:
  https://kubernetes.io/docs/tasks/administer-cluster/manage-resources/memory-default-namespace/
- Pod Priority and Preemption (PriorityClass, `preemptionPolicy`):
  https://kubernetes.io/docs/concepts/scheduling-eviction/pod-priority-preemption/
- Deployment rolling update (`maxSurge` / `maxUnavailable`, Recreate):
  https://kubernetes.io/docs/concepts/workloads/controllers/deployment/#strategy
- kubectl custom columns:
  https://kubernetes.io/docs/reference/kubectl/#custom-columns
- `kubectl set resources`:
  https://kubernetes.io/docs/reference/kubectl/generated/kubectl_set/kubectl_set_resources/
