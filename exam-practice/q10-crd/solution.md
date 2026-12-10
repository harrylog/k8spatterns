# Question 10 — Solution: CustomResourceDefinitions + aggregated RBAC

Book patterns: **Operator** (`advanced/Operator`, whose `config-watcher-crd.yml`
is the CRD used here) and **Access Control** (`security/AccessControl`,
aggregated ClusterRoles).

---

## 1. Understanding the problem

### What a CRD is

A CustomResourceDefinition teaches the API server a new REST resource. Once it
is *Established*, `kubectl get/apply/explain` treat it like a built-in.

```
CRD  configwatchers.k8spatterns.com          <- metadata.name = <plural>.<group>
 ├─ spec.group:  k8spatterns.com             <- apiVersion of CRs: k8spatterns.com/<version>
 ├─ spec.names:  kind ConfigWatcher, plural configwatchers, shortNames [cw]
 ├─ spec.scope:  Namespaced
 └─ spec.versions[]:
      - name: v1  served: true  storage: true
        schema.openAPIV3Schema   <- validation + the text `kubectl explain` shows

  kubectl apply  ConfigWatcher (k8spatterns.com/v1)
        │
        ▼
  API server ── is the group/version served?   no  -> "no matches for kind … in version …"
        │ yes
        ├── unknown fields? (kubectl defaults to --validate=strict) -> "unknown field spec.configmap"
        ├── types / required / minLength (schema)                  -> "spec.podSelector: Invalid value: string"
        ▼
      stored in etcd
```

### The CRDs in this cluster

| CRD name | `spec.group` | In `k8spatterns.com`? |
|---|---|---|
| `configwatchers.k8spatterns.com` | `k8spatterns.com` | **yes** |
| `webapps.k8spatterns.com`        | `k8spatterns.com` | **yes** |
| `backups.ops.k8spatterns.com`    | `ops.k8spatterns.com` | no, a *different* group that merely ends with the same string |
| `configwatchers.k8spatterns.io`  | `k8spatterns.io` | no, a different group with the same Kind |

So `kubectl get crd | grep k8spatterns.com` gives 3 lines, and one of them is wrong.
Filter on the **group field**, not on the name.

### RBAC aggregation

The built-in `view`, `edit` and `admin` ClusterRoles have **no fixed rules**.
They carry an `aggregationRule`, and the controller-manager keeps copying into
them the rules of every ClusterRole that carries a matching label:

```
ClusterRole view
  aggregationRule:
    clusterRoleSelectors:
    - matchLabels:
        rbac.authorization.k8s.io/aggregate-to-view: "true"
  rules: <filled in by the clusterrole-aggregation controller>
            ▲
            │ copied automatically
ClusterRole configwatcher-view                      (you create this)
  labels: rbac.authorization.k8s.io/aggregate-to-view: "true"
  rules:  k8spatterns.com / configwatchers / get,list,watch

RoleBinding enceladus/auditor-view ──> view ──> auditor     (unchanged)
RoleBinding <anywhere>/<anything>  ──> view ──> ...         (also covered)
```

"Every subject that holds `view`" combined with "don't touch `view` or any
binding" leaves only one solution: aggregation.

Bonus: `edit` aggregates `aggregate-to-edit`, and `view`'s own built-in
ClusterRoles also carry that label, so whatever you aggregate into `view` also
shows up in `edit` and `admin`.

---

## 2. The solution

### Step 1: CRDs of group `k8spatterns.com`

```bash
kubectl get crd -o custom-columns=NAME:.metadata.name,GROUP:.spec.group
```

Then write only the exact-group matches:

```bash
kubectl get crd -o json \
  | jq -r '.items[] | select(.spec.group=="k8spatterns.com") | .metadata.name' \
  > course/10/crds.txt
cat course/10/crds.txt
```
```
configwatchers.k8spatterns.com
webapps.k8spatterns.com
```

Without `jq` (the exam terminal has it, but just in case), use
`custom-columns` and awk with an exact field match:

```bash
kubectl get crd --no-headers -o custom-columns=N:.metadata.name,G:.spec.group \
  | awk '$2=="k8spatterns.com"{print $1}' > course/10/crds.txt
```

### Step 2: documentation of `spec.podSelector`

```bash
kubectl explain configwatchers.spec.podSelector --api-version=k8spatterns.com/v1 > course/10/podselector.txt
cat course/10/podselector.txt
```
```
GROUP:      k8spatterns.com
KIND:       ConfigWatcher
VERSION:    v1

FIELD: podSelector <map[string]string>

DESCRIPTION:
    Label selector (map of label key to value) used for selecting the Pods to
    restart when the watched ConfigMap changes.
```

Two CRDs share the plural `configwatchers`. Pin the group with
`--api-version=k8spatterns.com/v1` (or write the fully qualified form
`kubectl explain configwatchers.k8spatterns.com.spec.podSelector`, or use the
unique short name `cw`), and **check the `GROUP:` line** in the output. The
`k8spatterns.io` variant says "DEPRECATED legacy io API".

### Step 3: fix `course/10/web-watcher.yaml`

Apply it and read the errors one at a time:

```bash
kubectl apply -f course/10/web-watcher.yaml
# error: no matches for kind "ConfigWatcher" in version "k8spatterns.com/v1beta1"
kubectl api-resources --api-group=k8spatterns.com      # -> only v1 is served
kubectl explain cw.spec --api-version=k8spatterns.com/v1   # -> configMap <string> -required-, podSelector <map[string]string> -required-
```

The three bugs:

| Line in the file | Problem | Fix |
|---|---|---|
| `apiVersion: k8spatterns.com/v1beta1` | version not served by the CRD | `k8spatterns.com/v1` |
| `configmap: webapp-config` | field names are case-sensitive; `configmap` is unknown (strict validation rejects it, and the required `configMap` is missing) | `configMap:` |
| `podSelector: app=webapp` | schema type is `map[string]string`, not a string | a YAML map: `app: webapp` |

The complete fixed file (`vim course/10/web-watcher.yaml`, replace the whole content):

```yaml
apiVersion: k8spatterns.com/v1
kind: ConfigWatcher
metadata:
  name: web-watcher
  namespace: enceladus
spec:
  configMap: webapp-config
  podSelector:
    app: webapp
```

`podSelector:` sits at 2 spaces (under `spec:`), and `app: webapp` at 4 spaces
under it. Then:

```bash
kubectl apply -f course/10/web-watcher.yaml
kubectl -n enceladus get cw
```
```
NAME          CONFIGMAP       PODSELECTOR
web-watcher   webapp-config   {"app":"webapp"}
```

### Step 4: aggregate read access into `view`

Check the built-in label first instead of guessing it:

```bash
kubectl get clusterrole view -o jsonpath='{.aggregationRule}{"\n"}'
# {"clusterRoleSelectors":[{"matchLabels":{"rbac.authorization.k8s.io/aggregate-to-view":"true"}}]}
```

Imperatively (two commands):

```bash
kubectl create clusterrole configwatcher-view \
  --verb=get,list,watch --resource=configwatchers.k8spatterns.com
kubectl label clusterrole configwatcher-view rbac.authorization.k8s.io/aggregate-to-view=true
```

`--resource=configwatchers.k8spatterns.com` is the `resource.group` form. It
sets `apiGroups: ["k8spatterns.com"]`. Plain `--resource=configwatchers` would
also resolve, but you can't tell which of the two groups kubectl picked. Always
qualify it when names collide.

Declaratively (`configwatcher-view.yaml`):

```yaml
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRole
metadata:
  name: configwatcher-view
  labels:
    rbac.authorization.k8s.io/aggregate-to-view: "true"
rules:
- apiGroups: ["k8spatterns.com"]
  resources: ["configwatchers"]
  verbs: ["get", "list", "watch"]
```

```bash
kubectl apply -f configwatcher-view.yaml
```

The label value must be the **string** `"true"`. YAML `true` without quotes is
a boolean, and `kubectl apply` rejects it for a label.

### Verify

```bash
kubectl get clusterrole view -o yaml | grep -A4 k8spatterns.com    # rule copied in
kubectl auth can-i list configwatchers.k8spatterns.com -n enceladus --as=auditor    # yes
kubectl auth can-i create configwatchers.k8spatterns.com -n enceladus --as=auditor  # no
kubectl auth can-i list configwatchers.k8spatterns.io -n enceladus --as=auditor     # no
kubectl auth can-i list webapps.k8spatterns.com -n enceladus --as=auditor           # no
kubectl -n enceladus get cw --as=auditor
./verify.sh
```

---

## 3. Why

- **Filter by `.spec.group`, not by name.** A CRD's name is `<plural>.<group>`, so
  `backups.ops.k8spatterns.com` *contains* `k8spatterns.com` but its group is
  `ops.k8spatterns.com`. The API group is an exact string, not a suffix hierarchy.
- **`kubectl explain`, not copy/paste from the CRD.** The task says "using
  kubectl". `explain` reads the published OpenAPI schema, the same thing that
  validates the resources. Its output (GROUP/KIND/VERSION/FIELD/DESCRIPTION) is
  what the grader expects.
- **Fix the manifest, not the CRD.** Adding `v1beta1` to the CRD or loosening
  the schema would make the bad manifest pass, but it changes the API for every
  client, and the note forbids it.
- **Aggregation instead of a binding.** A new RoleBinding for `auditor` covers
  one user in one namespace. The task asks for *every* holder of `view`, now
  and in the future. That's exactly what `aggregate-to-view` is for, and it's how
  operators (OLM, cert-manager, Prometheus Operator…) ship their CRD read
  permissions.
- **Only `get,list,watch` on `k8spatterns.com/configwatchers`.** `view` means
  read-only. Wildcards in `apiGroups` or `resources` would leak `webapps` and
  the `k8spatterns.io` decoy.

---

## 4. Other ways to solve it

**Step 1**
- `kubectl api-resources --api-group=k8spatterns.com` shows the right
  resources, but prints *resource* names (`configwatchers`), not CRD names
  (`configwatchers.k8spatterns.com`). It's fine for checking, but you'd have to add
  the group yourself.
- `kubectl get crd -o name` prints `customresourcedefinition.apiextensions.k8s.io/<name>`.
  The grader tolerates that prefix, but "the names" means the bare names.

**Step 2**
- `kubectl get crd configwatchers.k8spatterns.com -o jsonpath='{...podSelector.description}'`
  gives only the description text, not the explain output, and doesn't
  "use kubectl explain". Avoid it here.
- `kubectl explain ... --recursive` is useful for exploring, but it lists
  field names only, without descriptions.

**Step 4**

| Approach | Satisfies the task? | Why |
|---|---|---|
| ClusterRole labelled `aggregate-to-view: "true"` | **yes** | every holder of `view` gets it automatically |
| `kubectl edit clusterrole view` and add a rule | no | forbidden; the aggregation controller also **overwrites** `rules` of an aggregated role, so the edit vanishes |
| New Role + RoleBinding for `auditor` | no | only one subject in one namespace, and new bindings are forbidden |
| New ClusterRoleBinding for `auditor` | no | cluster-wide, forbidden, and still not "every holder of view" |
| Label `aggregate-to-edit` or `aggregate-to-admin` | no | flows *up* to edit/admin, not to view |
| Rule with `apiGroups: ["*"]` or `resources: ["*"]` | no | leaks webapps / the k8spatterns.io decoy |

---

## 5. Common mistakes

- `grep k8spatterns.com` in step 1 and including `backups.ops.k8spatterns.com`.
- Running `kubectl explain configwatchers.spec.podSelector` without checking which
  group it resolved to. Always read the `GROUP:` line.
- Changing `apiVersion` but keeping `configmap` lower-case: the error is then
  `unknown field "spec.configmap"`. With `--validate=false` the field is
  **silently pruned**, and you get `spec.configMap: Required value` instead.
- Writing `podSelector: {app=webapp}` or `"app: webapp"` (a quoted string). It must be a map.
- Creating the CR in `default` because `metadata.namespace` was deleted while
  editing. Keep the namespace or pass `-n enceladus`.
- Label value `true` without quotes in YAML. Or a typo such as
  `aggregate-to-viewer`: nothing fails, the rule just never shows up in `view`.
  Check with `kubectl get clusterrole view -o yaml`.
- Giving `verbs: ["*"]`: read-only means get/list/watch.

---

## 6. Docs to bookmark

- CRDs: https://kubernetes.io/docs/tasks/extend-kubernetes/custom-resources/custom-resource-definitions/
- Custom resources (concepts): https://kubernetes.io/docs/concepts/extend-kubernetes/api-extension/custom-resources/
- Aggregated ClusterRoles: https://kubernetes.io/docs/reference/access-authn-authz/rbac/#aggregated-clusterroles
- Default roles (view/edit/admin): https://kubernetes.io/docs/reference/access-authn-authz/rbac/#user-facing-roles
- `kubectl explain`: https://kubernetes.io/docs/reference/kubectl/generated/kubectl_explain/
- `kubectl create clusterrole`: https://kubernetes.io/docs/reference/kubectl/generated/kubectl_create/kubectl_create_clusterrole/
