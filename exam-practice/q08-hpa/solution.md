# Solution — Question 8 (HorizontalPodAutoscaler)

> Inspired by the **Elastic Scale** pattern (Kubernetes Patterns, ch. 29,
> `advanced/ElasticScale/`, see `hpa.yml`). Key ideas from the chapter:
> horizontal scaling adds or removes Pod replicas based on observed metrics;
> the HPA can only work if the Pods **declare CPU requests** (Predictable
> Demands again), because utilization is measured *relative to the request*.

---

## 1. Understanding the problem

### How the HPA control loop works

```
              every 15 s
┌──────────────────────────────────────┐
│ HPA controller (kube-controller-mgr) │
└──────┬─────────────────────────┬─────┘
       │ ① read metrics           │ ③ write .spec.replicas
       ▼                          ▼
 metrics-server ◀── kubelet    Deployment api ──▶ ReplicaSet ──▶ Pods
 (metrics.k8s.io)  (cAdvisor)

② desired = ceil( currentReplicas × currentUtilization / targetUtilization )

   utilization = actual CPU usage / CPU REQUEST        ← needs a request!
```

Example: 2 Pods, each using 60m with a 50m request → utilization 120%.
Target 60% → `ceil(2 × 120 / 60)` = 4 replicas.

### Fault 1: no CPU request

The Deployment's container has **no** `resources`. Utilization is
`usage ÷ request`; with no request there is nothing to divide by:

```
kubectl -n himalia describe hpa api-v1
  ScalingActive  False  FailedGetResourceMetric  … failed to get cpu utilization:
                 missing request for cpu in container api of Pod api-767858df55-zks9q
kubectl -n himalia get hpa
  api-v1   Deployment/api   cpu: <unknown>/80%   1   3   1
```

`<unknown>` in TARGETS = the HPA can't compute utilization. There are
two usual causes: **missing requests** (as here), or metrics-server not
working (`kubectl top pod` fails then).

### Fault 2: an old HPA on the same Deployment

`api-v1` (created with `autoscaling/v1`) also targets Deployment `api`. If
two HPAs select the same Pods, the controller refuses to act on **either**:

```
kubectl -n himalia describe hpa api
  ScalingActive  False  AmbiguousSelector  pods by selector app=api are controlled
                 by multiple HPAs: [himalia/api-v1 himalia/api]
```

Tricky: in testing the Deployment still went from 1 to 2 replicas before the
conflict was detected, so `REPLICAS 2` looks as if it works. TARGETS stays
`<unknown>` and nothing scales further under load.

### Scaling behavior (`spec.behavior`, autoscaling/v2 only)

```
behavior:
  scaleDown:
    stabilizationWindowSeconds: 120   ← use the HIGHEST recommendation of the
                                        last 120 s → no flapping after a spike
  scaleUp:                            ← (defaults: window 0 s, may double or +4 Pods per 15 s)
```

The default scale-down window is **300 s**. The task wants 120 s.
`kubectl autoscale` **cannot** set `behavior`, so this part needs YAML.

### Before

```
NAME                                         REFERENCE        TARGETS              MINPODS   MAXPODS   REPLICAS
horizontalpodautoscaler.autoscaling/api-v1   Deployment/api   cpu: <unknown>/80%   1         3         1
NAME                  READY   UP-TO-DATE   AVAILABLE
deployment.apps/api   1/1     1            1
```

---

## 2. The solution

### Step 1: CPU request on the container

**Imperative:**

```bash
kubectl -n himalia set resources deploy api -c api --requests=cpu=50m
kubectl -n himalia rollout status deploy api
```

**Declarative** (`kubectl -n himalia edit deploy api`): the container after
editing. Add `resources:` at the same indentation as `ports:`:

```yaml
    spec:
      terminationGracePeriodSeconds: 5
      containers:
      - name: api
        image: busybox:stable
        command:
        - sh
        - -c
        - mkdir -p /www && echo api ok > /www/index.html && exec httpd -f -p 8080 -h /www
        ports:
        - containerPort: 8080
          protocol: TCP
        resources:              # ← NEW
          requests:
            cpu: 50m
```

### Step 2: remove the old HPA

```bash
kubectl -n himalia get hpa                      # api-v1 → Deployment/api
kubectl -n himalia delete hpa api-v1
```

### Step 3: create the HPA

**Imperative + patch** (fastest; `autoscale` creates an `autoscaling/v2`
object but can't set `behavior`):

```bash
kubectl -n himalia autoscale deploy api --name=api --min=2 --max=6 --cpu-percent=60
kubectl -n himalia patch hpa api --type=merge \
  -p '{"spec":{"behavior":{"scaleDown":{"stabilizationWindowSeconds":120}}}}'
```

> Without `--name`, the HPA is named after the Deployment, which here is
> `api` anyway. Check `kubectl autoscale -h` for the CPU flag your version
> has: `--cpu-percent=60` on v1.33 (tested); newer releases add `--cpu`.

**Declarative** (`kubectl -n himalia autoscale … --dry-run=client -o yaml > hpa-api.yaml`,
then add `behavior`):

```yaml
apiVersion: autoscaling/v2
kind: HorizontalPodAutoscaler
metadata:
  name: api
  namespace: himalia
spec:
  scaleTargetRef:
    apiVersion: apps/v1
    kind: Deployment
    name: api
  minReplicas: 2
  maxReplicas: 6
  metrics:
  - type: Resource
    resource:
      name: cpu
      target:
        type: Utilization
        averageUtilization: 60
  behavior:                       # directly under spec:, same level as metrics:
    scaleDown:
      stabilizationWindowSeconds: 120
```

```bash
kubectl apply -f hpa-api.yaml
```

---

## 3. After: check that everything works

```bash
kubectl -n himalia get hpa
# NAME  REFERENCE       TARGETS      MINPODS  MAXPODS  REPLICAS
# api   Deployment/api  cpu: 2%/60%  2        6        2        ← a number, not <unknown>
kubectl -n himalia describe hpa api | grep -A4 Conditions
# ScalingActive  True  ValidMetricFound
kubectl -n himalia get hpa api -o jsonpath='{.spec.behavior.scaleDown}{"\n"}'
# {"policies":[…],"selectPolicy":"Max","stabilizationWindowSeconds":120}
```

Watch it scale under load (two terminals):

```bash
# terminal 1
kubectl -n himalia get hpa api -w

# terminal 2: burn CPU in one Pod for 90 s
POD=$(kubectl -n himalia get pod -l app=api -o name | head -1)
kubectl -n himalia exec $POD -- timeout 90 sh -c 'while :; do :; done'
```

In testing, TARGETS jumped to about `2000%/60%` and REPLICAS went 2 → 6 within
about 60 s. After the load ends, the replicas stay at 6 for **at least
120 s** (the stabilization window), then drop back to 2. Without the
`behavior` change that would take 5 minutes.

> `kubectl top` lags by one sample (15 s resolution here). Shortly after
> the load stops you may still see high values.

---

## 4. Why

- **Request, not limit.** The HPA uses `requests.cpu` as the 100% baseline.
  A limit alone also works, because the request defaults to the limit, but
  then you'd have a CPU limit the task didn't ask for, which throttles the app.
- **`minReplicas: 2`.** The HPA immediately scales the Deployment up to 2;
  you don't touch `replicas` yourself. After an HPA owns a Deployment, leave
  `spec.replicas` alone. Re-applying a manifest with `replicas: 1` would
  fight the HPA. Common practice: remove `replicas` from the manifest.
- **Delete instead of edit `api-v1`.** The task requires an HPA *named*
  `api`. Objects can't be renamed, and two HPAs on one target is exactly the
  fault.
- **autoscaling/v2.** v1 only knows `targetCPUUtilizationPercentage` and has
  no `behavior`. v2 is the current API.

---

## 5. Other ways to solve it

| Approach | Valid? | Notes |
|---|---|---|
| `autoscale` + `patch` for behavior | ✅ | fastest |
| full YAML (`--dry-run=client -o yaml` + edit) | ✅ | best when you need behavior anyway |
| edit `api-v1` to v2 settings | ❌ | name must be `api` |
| keep `api-v1` and add `api` | ❌ | `AmbiguousSelector`, nothing scales |
| set `limits.cpu: 50m` only | ⚠️ | works (request = limit) but adds throttling the task didn't ask for |
| `kubectl scale deploy api --replicas=2` | ❌ | not autoscaling; the HPA overwrites it anyway |
| `averageValue: 30m` instead of Utilization 60% | ❌ | equivalent at 50m, but the task asks for utilization |

---

## 6. Common mistakes

1. **Forgetting the CPU request.** You get `<unknown>` forever. Always check
   `describe hpa` → Conditions.
2. **Not looking for existing HPAs.** `kubectl get hpa` before creating one.
3. **`behavior` at the wrong level.** It sits under `spec`, not under
   `metrics[]` or `scaleTargetRef`.
4. **`stabilizationWindowSeconds` under `scaleUp`.** The task says scale-**down**.
5. **`set resources` without `-c api`** in multi-container Pods hits every
   container. Harmless here, but a good habit.
6. **Expecting `kubectl autoscale` to do everything.** It has no flags for
   behavior or for memory/custom metrics.
7. **Testing too early.** metrics-server needs one or two samples (15–30 s)
   after Pods start before TARGETS shows a number.

### Exam tips

- `kubectl explain hpa.spec.behavior.scaleDown --api-version=autoscaling/v2`
  shows the field names when you can't remember them.
- Generate the skeleton with `kubectl autoscale … --dry-run=client -o yaml`,
  then add `behavior`. That's less typing than copying from the docs.
- `kubectl top pod` working = metrics-server works. If it fails, the HPA
  problem isn't the HPA.

---

## 7. Docs to bookmark

- Horizontal Pod Autoscaling (algorithm, conditions, behavior):
  https://kubernetes.io/docs/concepts/workloads/autoscaling/horizontal-pod-autoscale/
- Configurable scaling behavior (stabilization window, policies):
  https://kubernetes.io/docs/concepts/workloads/autoscaling/horizontal-pod-autoscale/#configurable-scaling-behavior
- HPA walkthrough (YAML to copy, load test):
  https://kubernetes.io/docs/tasks/run-application/horizontal-pod-autoscale-walkthrough/
- `kubectl autoscale`:
  https://kubernetes.io/docs/reference/kubectl/generated/kubectl_autoscale/
- Resource management for Pods (requests vs limits):
  https://kubernetes.io/docs/concepts/configuration/manage-resources-containers/
