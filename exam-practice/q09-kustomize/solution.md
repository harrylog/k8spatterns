# Question 9 — Solution: Kustomize overlay

Book pattern: **Declarative Deployment / Immutable Configuration**
(`configuration/ImmutableConfiguration`). Kustomize turns one set of
manifests into several environments without templates, and its
`configMapGenerator` makes every config change an *immutable, new* ConfigMap
that triggers a rollout.

---

## 1. Understanding the problem

### What Kustomize does

`kubectl kustomize DIR` (or `kubectl apply -k DIR`) reads `DIR/kustomization.yaml`,
loads the resources it lists, runs **transformers** on them (namespace, labels,
images, replicas, patches), runs **generators** (ConfigMaps/Secrets), and prints
plain YAML. Nothing Kustomize-specific reaches the API server.

```
course/9/
├── base/                         <- shared by every environment (don't touch)
│   ├── kustomization.yaml        resources + labels app=web + configMapGenerator
│   ├── deployment.yaml           web, 1 replica, busybox:stable, envFrom web-config
│   └── service.yaml              web :80 -> 8080
└── overlays/
    └── prod/
        └── kustomization.yaml    <- you write this: "base + these changes"

   base ──┬── kubectl apply -n io-dev ──>  io-dev  (hello-dev, 1 replica)
          │
          └── overlays/prod ── kubectl apply -k ──> io (hello-prod, 3 replicas, env=prod)
```

### The generated ConfigMap and its hash suffix

The base doesn't contain a ConfigMap manifest; it contains a **generator**:

```yaml
configMapGenerator:
- name: web-config
  literals: [GREETING=hello-dev, LOG_LEVEL=debug]
```

Kustomize creates `web-config-<hash of the content>` and **rewrites every
reference** to `web-config` (here the Deployment's `envFrom`) to that name.

```
content changes  ->  new hash  ->  new ConfigMap name  ->  Pod template changes  ->  rollout
```

That's why a config change rolls out the Pods automatically. An env var from a
ConfigMap is read only when the container starts, so a plain edited ConfigMap
would never reach running Pods.

### The trap: one generator name, two places

The base already generates `web-config`. If the overlay declares
`configMapGenerator: - name: web-config` again **without a `behavior`**,
the build fails:

```
error: merging from generator ... exists; behavior must be merge or replace
```

- `behavior: merge`: base keys + your keys (yours win). Exactly what the task asks for.
- `behavior: replace`: throws the base keys away. `LOG_LEVEL` disappears, so that's wrong here.
- `behavior: create` (the default): only for a new name.

---

## 2. The solution

### Step 1: Look at the base (read-only)

```bash
cd exam-practice/q09-kustomize
cat course/9/base/kustomization.yaml
kubectl kustomize course/9/base          # what the base renders to
```

### Step 2: Write the overlay

```bash
mkdir -p course/9/overlays/prod
vim course/9/overlays/prod/kustomization.yaml
```

Complete file (in vim use `:set paste` before inserting, so the indentation is kept):

```yaml
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization

resources:
- ../../base

namespace: io

labels:
- pairs:
    env: prod
  includeTemplates: true

replicas:
- name: web
  count: 3

images:
- name: busybox
  newTag: "1.37"

configMapGenerator:
- name: web-config
  behavior: merge
  literals:
  - GREETING=hello-prod
```

Block by block (all top-level keys, indented 0 spaces):

| Key | Task item | What it does |
|---|---|---|
| `resources: - ../../base` | uses the base | path is **relative to the overlay directory** |
| `namespace: io` | 1 | sets `metadata.namespace` on every namespaced object |
| `labels` + `includeTemplates: true` | 2 | adds `env: prod` to every object **and** to `spec.template.metadata.labels` (the Pods) |
| `replicas` | 3 | sets `spec.replicas` of Deployment `web` |
| `images` | 4 | rewrites every container whose image name is `busybox`. Quote `"1.37"`, or YAML reads it as the number 1.37 |
| `configMapGenerator` + `behavior: merge` | 5 | overrides only `GREETING`, keeps `LOG_LEVEL=debug` |

### Step 3: Render, check, save

```bash
kubectl kustomize course/9/overlays/prod
kubectl kustomize course/9/overlays/prod > course/9/prod-manifest.yaml
```

Check the output: every object has `namespace: io` and `env: prod`, the
Deployment has `replicas: 3` and `image: busybox:1.37`, and the ConfigMap is
called `web-config-xxxxxxxxxx` with both keys, under the same name in the
Deployment's `envFrom`.

(Standalone `kustomize build course/9/overlays/prod` gives the same output.)

### Step 4: Create the namespace and apply

`namespace: io` only **sets the field**. It doesn't create the namespace:

```bash
kubectl create namespace io
kubectl apply -k course/9/overlays/prod
```

### Step 5: Verify

```bash
kubectl -n io get deploy,svc,cm,pod --show-labels
kubectl -n io rollout status deploy/web
kubectl -n io get deploy web -o jsonpath='{.spec.template.spec.containers[0].image}{"\n"}'
kubectl -n io get cm -l app=web -o yaml | grep -A3 '^  data:'
kubectl -n io exec deploy/web -- wget -qO- http://web        # hello-prod
kubectl -n io-dev exec deploy/web -- wget -qO- http://web    # still hello-dev
./verify.sh
```

---

## 3. Why

- **Overlay instead of editing the base**: the base is shared. `io-dev` was
  deployed from it, and the next dev deploy would pick up prod changes. An
  overlay states only the *difference*.
- **`labels` + `includeTemplates: true` instead of `includeSelectors`**: the
  task asks for the label on the objects and the Pods. Adding it to selectors
  also works on a *fresh* namespace, but on an existing Deployment it would fail,
  because `spec.selector` is immutable. `includeTemplates` adds the label to the
  Pods without touching selectors. That's the safe default.
- **`behavior: merge`**: "all other keys keep their values from the base"
  means merge. `replace` would drop `LOG_LEVEL`.
- **Keeping the hash suffix**: it makes a config change roll out the Pods, and
  it keeps the old ConfigMap around, so `kubectl rollout undo` gets the old config
  back too. That's the Immutable Configuration pattern.
- **`kubectl create ns io` separately**: simplest. Adding a `Namespace`
  resource to the overlay is also valid (see below).

---

## 4. Other ways to solve it

**a) `commonLabels: {env: prod}`** (deprecated, still works). It adds the label
everywhere, *including selectors*. That works here because `io` is new, but
`kubectl kustomize` prints a deprecation warning, and re-applying onto an existing
Deployment with a changed selector fails (`field is immutable`).

**b) A patch instead of the `replicas` / `images` fields**:

```yaml
patches:
- target:
    kind: Deployment
    name: web
  patch: |-
    - op: replace
      path: /spec/replicas
      value: 3
    - op: replace
      path: /spec/template/spec/containers/0/image
      value: busybox:1.37
```

or a strategic-merge patch file:

```yaml
# course/9/overlays/prod/deploy-patch.yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: web
spec:
  replicas: 3
  template:
    spec:
      containers:
      - name: web
        image: busybox:1.37
```

```yaml
# in kustomization.yaml
patches:
- path: deploy-patch.yaml
```

All valid. The dedicated fields are shorter and harder to get wrong.

**c) `Namespace` object in the overlay**: add `namespace.yaml`
(`apiVersion: v1 / kind: Namespace / metadata: name: io`) to `resources`.
`kubectl apply -k` sorts Namespaces first, so a single apply works. Valid.

**d) `kustomize edit` commands** (needs the standalone `kustomize` binary;
these are fast on the exam if it's installed):

```bash
cd course/9/overlays/prod
kustomize create --resources ../../base
kustomize edit set namespace io
kustomize edit add label env:prod --without-selector --include-templates
kustomize edit set replicas web=3
kustomize edit set image busybox=busybox:1.37
kustomize edit add configmap web-config --behavior=merge --from-literal=GREETING=hello-prod
```

**e) Editing the cluster by hand** (`kubectl scale`, `set image`, `label`):
it doesn't satisfy the task. There's no overlay, the ConfigMap isn't
generated, and the next `apply -k` would undo it. verify.sh catches this.

**f) Editing the base / copying base files into the overlay**: forbidden by the Note.

| Approach | Satisfies task? | Notes |
|---|---|---|
| `labels`+`includeTemplates`, `replicas`, `images`, generator `merge` | ✅ | reference answer |
| `commonLabels` | ✅ (here) | deprecated, also changes selectors |
| JSON6902 / strategic-merge patches | ✅ | more typing |
| `Namespace` resource in overlay | ✅ | single `apply -k` |
| generator without `behavior` | ❌ | build error |
| generator `behavior: replace` | ❌ | `LOG_LEVEL` lost |
| `disableNameSuffixHash: true` | ❌ | forbidden; config changes no longer roll out |
| hand edits with kubectl | ❌ | no overlay, not reproducible |

---

## 5. Common mistakes

1. **Generator without `behavior: merge`**, which gives "behavior must be merge or replace".
2. **`behavior: replace`**: silently drops the other keys.
3. **Forgetting to create namespace `io`**: `apply -k` fails with `namespaces "io" not found`.
4. **Wrong relative path**: `resources: - base` or `- ../base`. It's relative
   to the overlay directory, so `../../base`.
5. **`newTag: 1.37` unquoted**: YAML reads it as a float. It happens to work
   here, but `1.30` would become `1.3`. Always quote tags.
6. **`labels` without `includeTemplates`**: the Deployment gets the label, the Pods don't.
7. **`kubectl apply -f course/9/overlays/prod`** instead of `-k`: kubectl
   tries to apply `kustomization.yaml` as a manifest and fails.
8. **Writing `prod-manifest.yaml` from the base** or before the last overlay
   change. Regenerate it at the end.
9. **`kubectl edit cm web-config-…` in io**: the Pods never see the change
   (env vars are read at start), and the next apply reverts it.

---

## 6. Docs to bookmark

- Kustomize task page (generators, `behavior`, transformers, bases/overlays):
  https://kubernetes.io/docs/tasks/manage-kubernetes-objects/kustomization/
- ConfigMaps (env vars aren't updated in running Pods):
  https://kubernetes.io/docs/concepts/configuration/configmap/
- Declarative management with config files (`apply -k` vs `-f`):
  https://kubernetes.io/docs/tasks/manage-kubernetes-objects/declarative-config/
