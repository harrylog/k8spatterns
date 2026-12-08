# Question 10 — Weight: 7%

> **Context**
> You must connect to the correct host. Failure to do so may result in a zero score.
> `[candidate@base] $ ssh cka-node10`
> *(Practice note: just use your local cluster — run `./setup.sh` first.)*

---

**Task**

An operator team has installed several CustomResourceDefinitions in the cluster.

1. Write the names of **all** CustomResourceDefinitions that belong to the API
   group `k8spatterns.com` to the file `course/10/crds.txt`, one name per line.

2. Using `kubectl`, extract the documentation of the field `spec.podSelector`
   of the custom resource `ConfigWatcher` (API group `k8spatterns.com`) and
   save it to `course/10/podselector.txt`.

3. The manifest `course/10/web-watcher.yaml` should create a `ConfigWatcher`
   named `web-watcher` in namespace `enceladus`, but it can't be applied. Fix
   the manifest and create the resource. The `ConfigWatcher` must watch the
   ConfigMap `webapp-config` and select the Pods with the label `app=webapp`.

4. The user `auditor` is bound to the built-in ClusterRole `view` in namespace
   `enceladus`, but cannot see `ConfigWatchers`. Make sure that **every**
   subject that holds the ClusterRole `view` can `get`, `list` and `watch`
   `ConfigWatchers` of API group `k8spatterns.com`.

> **Note**
> - Do not modify or delete any CustomResourceDefinition.
> - Do not modify the ClusterRole `view` or any existing RoleBinding or ClusterRoleBinding, and do not create new bindings.
> - Grant no other permissions: no write access, and no access to other resources or API groups.
