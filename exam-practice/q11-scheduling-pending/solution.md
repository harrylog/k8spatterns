# Question 11 — Solution: Pending Pods (taints, nodeSelector, anti-affinity, node affinity)

Book pattern: **Automated Placement** (`foundational/AutomatedPlacement`:
`node-selector.yml`, `node-affinity.yml`, `pod-affinity.yml`, `tolerations.yml`).

---

## 1. Understanding the problem

### How the scheduler decides

Every Pod with an empty `spec.nodeName` goes through the scheduler. For each
node it runs **filters** (hard yes/no), then **scores** the nodes that are left
(soft preferences), and binds the Pod to the best one.

```
            Pod (nodeName empty)
                    │
      ┌─────────────▼──────────────┐   FILTER (hard rules, all must pass)
      │ TaintToleration            │   untolerated NoSchedule taint?  -> rejected
      │ NodeAffinity               │   nodeSelector / required node affinity
      │ InterPodAffinity           │   required pod (anti-)affinity, BOTH directions
      │ NodeResourcesFit, ...      │
      └─────────────┬──────────────┘
                    │ nodes left: 0 -> Pod stays Pending + FailedScheduling event
                    ▼
      ┌────────────────────────────┐   SCORE (soft rules, only reorder nodes)
      │ preferred node affinity    │
      │ preferred pod anti-affinity│
      │ ScheduleAnyway spread      │
      └─────────────┬──────────────┘
                    ▼
              bind -> kubelet starts it
```

The reason a Pod is Pending is always in its events:

```bash
k -n rhea get pod
k -n rhea describe pod <pending-pod> | grep -A5 Events
k -n rhea get events --field-selector reason=FailedScheduling
```

On one node the scheduler reports **only the first filter that fails**. Fixing
one problem can therefore reveal the next. That's exactly what happens with
`report-api`.

### The node

```bash
k get node --show-labels          # or: k describe node | grep -A5 -E 'Labels|Taints'
k get node -o jsonpath='{.items[0].spec.taints}'
```

```
Labels:  k8spatterns.io/disk=ssd, kubernetes.io/hostname=..., ...
Taints:  dedicated=rhea:NoSchedule
```

### Problem 1: `report-api` has two layered faults

```
describe pod report-api-...:
  0/1 nodes are available: 1 node(s) had untolerated taint(s).          <- fault A
(after adding a toleration:)
  0/1 nodes are available: 1 node(s) didn't match Pod's node affinity/selector.  <- fault B
```

| Fault | Pod spec | Node | Fix |
|---|---|---|---|
| A | no tolerations | taint `dedicated=rhea:NoSchedule` | add a toleration |
| B | `nodeSelector: {disktype: ssd}` | label is `k8spatterns.io/disk=ssd` | point the selector at the real label |

"Must still be restricted to nodes with SSD disks" means: don't just delete the
nodeSelector, and (Note) don't add a `disktype` label to the node.

### Problem 2: `batch-runner` and required pod anti-affinity

```yaml
podAntiAffinity:
  requiredDuringSchedulingIgnoredDuringExecution:
  - labelSelector: {matchLabels: {app: batch-runner}}
    topologyKey: kubernetes.io/hostname
```

This says: "never put two `app=batch-runner` Pods in the same hostname
topology domain". Every node is its own hostname domain, so you get **at most
one replica per node**. One node gives one Running Pod; the other two are
Pending with `didn't match pod anti-affinity rules`.

The fix is to turn the hard rule into a soft one (`preferred…`). The scheduler
still spreads when it can, but co-locates when it must.

**The trap: the rollout deadlocks.** If you only change the affinity, the
rollout gets stuck:

```
old RS (required anti-affinity)          new RS (preferred)
  pod A  Running  on node1  ────────┐
  pod B  Pending                    │  InterPodAffinity is checked in BOTH directions:
  pod C  Pending                    │  the new Pod doesn't mind A,
                                    └─> but A's *required* anti-affinity rejects any
  new pod D  Pending  "didn't satisfy       app=batch-runner Pod on node1
              existing pods anti-affinity rules"
```

…and the Deployment controller won't remove pod A to make room:

```
replicas 3, strategy RollingUpdate, maxUnavailable 25% -> 0.75 -> rounds DOWN to 0
                                    maxSurge       25% -> 0.75 -> rounds UP   to 1
max Pods allowed to be gone = 0, and only 1 of 3 is available
  -> the controller may never scale the old RS down -> stuck forever
```

So you also have to get rid of the old Pods (see section 2 and section 4).

### Problem 3: `disk-probe` needs an OR across label values

`nodeSelector` only expresses `key=value` (AND of exact matches). "`ssd` **or**
`nvme`" needs **node affinity** with `operator: In`. The node is tainted, so
the Pod also needs the toleration. If you set `nodeName` instead, the scheduler
is skipped, the taint (NoSchedule) is never checked and the affinity is
ignored. That's why the Note forbids it.

---

## 2. The solution

### 2.1 report-api

```bash
k -n rhea edit deploy report-api
```

In vim, `/nodeSelector` jumps to the selector. Replace it, and add
`tolerations` at the **same indentation** as `nodeSelector` and `containers`
(they are all children of `spec.template.spec`, 6 spaces deep). The complete
Deployment afterwards:

```yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: report-api
  namespace: rhea
  labels:
    app: report-api
spec:
  replicas: 2
  selector:
    matchLabels:
      app: report-api
  template:
    metadata:
      labels:
        app: report-api
    spec:
      terminationGracePeriodSeconds: 2
      nodeSelector:
        k8spatterns.io/disk: ssd
      tolerations:
      - key: dedicated
        operator: Equal
        value: rhea
        effect: NoSchedule
      containers:
      - name: api
        image: busybox:stable
        command: ["sh", "-c", "mkdir -p /www && echo report-api > /www/index.html && httpd -f -p 8080 -h /www"]
        ports:
        - containerPort: 8080
```

(If you use `get -o yaml > file` + `apply` instead, the exported file also
carries `status`, `resourceVersion`, etc. `apply` tolerates them, but deleting
`status:` keeps the file readable.)

Verify:

```bash
k -n rhea rollout status deploy report-api
k -n rhea get pod -l app=report-api -o wide       # 2/2 Running, NODE filled in
```

### 2.2 batch-runner

```bash
k -n rhea edit deploy batch-runner
```

Make two changes in the same edit:

1. `spec.strategy` (2 spaces deep, sibling of `replicas`): replace the whole
   `RollingUpdate` block with `type: Recreate`. **Delete the `rollingUpdate:`
   sub-block too**, otherwise the API server rejects it (`may not be specified
   when strategy type is 'Recreate'`).
2. `spec.template.spec.affinity.podAntiAffinity`: required becomes preferred.
   The preferred form needs a `weight` and wraps the term in `podAffinityTerm:`.

The complete Deployment afterwards:

```yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: batch-runner
  namespace: rhea
  labels:
    app: batch-runner
spec:
  replicas: 3
  strategy:
    type: Recreate
  selector:
    matchLabels:
      app: batch-runner
  template:
    metadata:
      labels:
        app: batch-runner
    spec:
      terminationGracePeriodSeconds: 2
      tolerations:
      - key: dedicated
        operator: Equal
        value: rhea
        effect: NoSchedule
      affinity:
        podAntiAffinity:
          preferredDuringSchedulingIgnoredDuringExecution:
          - weight: 100
            podAffinityTerm:
              labelSelector:
                matchLabels:
                  app: batch-runner
              topologyKey: kubernetes.io/hostname
      containers:
      - name: runner
        image: busybox:stable
        command: ["sh", "-c", "while true; do echo processing batch; sleep 30; done"]
```

`Recreate` scales the old ReplicaSet to 0 and waits until its Pods are gone.
Only then does it create the new Pods, so the old required rule can't block
them.

Verify:

```bash
k -n rhea get rs -l app=batch-runner          # old RS 0, new RS 3/3
k -n rhea get pod -l app=batch-runner         # 3 Running, all on the same node
```

### 2.3 disk-probe

```bash
k -n rhea run disk-probe --image=busybox:stable $do --command -- sleep 3600 > disk-probe.yaml
vim disk-probe.yaml
```

Add `tolerations` and `affinity` under `spec` (2 spaces deep, siblings of
`containers`):

```yaml
apiVersion: v1
kind: Pod
metadata:
  labels:
    run: disk-probe
  name: disk-probe
  namespace: rhea
spec:
  tolerations:
  - key: dedicated
    operator: Equal
    value: rhea
    effect: NoSchedule
  affinity:
    nodeAffinity:
      requiredDuringSchedulingIgnoredDuringExecution:
        nodeSelectorTerms:
        - matchExpressions:
          - key: k8spatterns.io/disk
            operator: In
            values:
            - ssd
            - nvme
  containers:
  - name: disk-probe
    image: busybox:stable
    command:
    - sleep
    - "3600"
  restartPolicy: Always
```

```bash
k apply -f disk-probe.yaml
k -n rhea get pod disk-probe -o wide          # Running
k -n rhea get events --field-selector involvedObject.name=disk-probe | grep Scheduled
```

---

## 3. Why

- **Fix the Pod, not the node.** Taints and labels describe the node, and
  other teams rely on them (`rhea-staging` is still Pending, and should be).
  Removing the taint "works" but breaks the node's dedication. Adding
  `disktype=ssd` to the node "works" but invents a second, unofficial label.
  Both are forbidden by the Note.
- **Specific toleration (`key/value/effect`) rather than `operator: Exists`
  without a key.** An empty-key `Exists` tolerates *every* taint, including
  `node.kubernetes.io/unreachable` NoExecute, so the Pod would never be evicted
  from a dead node. It passes this grader, but it's bad practice.
- **Preferred anti-affinity keeps the intent.** "Spread whenever possible" is
  the textbook definition of a *soft* constraint. On a multi-node cluster the
  scheduler still spreads the replicas.
- **Recreate breaks the deadlock deterministically.** The old Pod's required
  anti-affinity is symmetric, and `maxUnavailable` rounds down to 0, so a
  rolling update can never finish here.
- **Node affinity with `In`** is the only built-in way to express OR over label
  values. `nodeSelector` can't.

---

## 4. Other ways to solve it

### batch-runner: getting past the stuck rollout

If you already changed only the affinity and the rollout is stuck:

| Approach | Works? | Notes |
|---|---|---|
| Add `strategy: Recreate` (above) | yes, immediately | cleanest, and permanent for this Deployment |
| `k -n rhea delete rs <old-rs>`, wait until its Pods are gone, then `k -n rhea delete pod --field-selector=status.phase=Pending` | yes | two steps. If you **only** delete the old RS, the new Pending Pods sit in the scheduler's "unschedulable" queue and are retried only after up to **5 minutes** (tested on this cluster) |
| `strategy.rollingUpdate.maxUnavailable: 3` (or `100%`) | yes | lets the controller kill all old Pods at once. Effectively Recreate |
| Temporarily `scale --replicas=0`, then back to 3 | yes | works, but the end state is what's graded and the Note says not to change replica count. Avoid it |
| Delete the Running old Pod | unreliable | the old RS immediately recreates one, and whichever Pod the scheduler binds first wins |

### batch-runner: alternatives for the soft spread

| Approach | Satisfies the task? |
|---|---|
| `preferredDuringScheduling…` pod anti-affinity, `topologyKey: kubernetes.io/hostname` | **yes** (reference) |
| `topologySpreadConstraints` `maxSkew: 1`, `topologyKey: kubernetes.io/hostname`, `whenUnsatisfiable: ScheduleAnyway` | **yes**. The modern way to spread |
| `topologySpreadConstraints` with `whenUnsatisfiable: DoNotSchedule` | **no**. With one node and maxSkew 1 it still works here (skew is 0 with one domain), but it's a *hard* rule. Graded as not "whenever possible" |
| Delete `affinity` completely | **no**. Loses "spread whenever possible" |
| `replicas: 1` | **no**. Changes replica count |

### report-api: alternatives

| Approach | Satisfies? |
|---|---|
| `nodeSelector: {k8spatterns.io/disk: ssd}` + toleration | **yes** (reference) |
| required node affinity `k8spatterns.io/disk In [ssd]` + toleration | **yes** |
| remove the nodeSelector | **no**. No longer restricted to SSD |
| `kubectl label node … disktype=ssd` | **no**. Modifies the node |
| `kubectl taint node … dedicated-` | **no**. Modifies the node |
| `nodeName: <node>` | **no**. Forbidden; it bypasses the scheduler and the taint check |

### disk-probe: alternatives

| Approach | Satisfies? |
|---|---|
| one term, `In [ssd, nvme]` | **yes** (reference) |
| two `nodeSelectorTerms`, one `In [ssd]`, one `In [nvme]` (terms are ORed) | **yes** |
| `nodeSelector: {k8spatterns.io/disk: ssd}` | **no**. Can't express "or nvme" |
| two `matchExpressions` in **one** term (`In [ssd]` and `In [nvme]`) | **no**. Expressions inside a term are ANDed, so no node matches |
| `preferredDuringScheduling…` | **no**. "May only be scheduled" is a hard rule |
| `nodeName` | **no**. Forbidden |

---

## 5. Common mistakes

- Fixing the selector, seeing the Pod still Pending, and not reading the
  **new** event. On one node only the first failing filter is reported.
- Adding `tolerations` under `spec:` of the Deployment instead of
  `spec.template.spec:`. The API server rejects it with
  `unknown field "spec.tolerations"`.
- Toleration with `operator: Equal` but no `value`. That matches only a taint
  with an *empty* value, not `dedicated=rhea`.
- Writing `preferredDuringSchedulingIgnoredDuringExecution` with the
  `required` term shape (no `weight` / `podAffinityTerm`): validation error.
- Changing the strategy to Recreate but leaving the `rollingUpdate:` block in.
- Trusting `kubectl rollout status` with a timeout. It just times out on the
  deadlock and tells you nothing. Look at `k get rs` and the Pending Pods'
  events (`didn't satisfy existing pods anti-affinity rules`).
- Putting `ssd` and `nvme` into two separate `matchExpressions` of the same
  term (AND instead of OR).
- Editing `rhea-staging/report-api` too. It's a decoy with the same name.

---

## 6. Docs to bookmark

- Assigning Pods to Nodes (nodeSelector, node affinity, inter-pod
  (anti-)affinity, nodeName):
  https://kubernetes.io/docs/concepts/scheduling-eviction/assign-pod-node/
- Taints and Tolerations:
  https://kubernetes.io/docs/concepts/scheduling-eviction/taint-and-toleration/
- Pod Topology Spread Constraints:
  https://kubernetes.io/docs/concepts/scheduling-eviction/topology-spread-constraints/
- Deployment strategy (Recreate, maxSurge/maxUnavailable):
  https://kubernetes.io/docs/concepts/workloads/controllers/deployment/#strategy
- Debug Pods (Pending):
  https://kubernetes.io/docs/tasks/debug/debug-application/debug-pods/
- Assign Pods to Nodes using Node Affinity (task page with YAML):
  https://kubernetes.io/docs/tasks/configure-pod-container/assign-pods-nodes-using-node-affinity/
