#!/usr/bin/env bash
# Grades Question 10.
set -uo pipefail
cd "$(dirname "$0")"
NS=enceladus
pass=0; fail=0
check() { if [ "$2" -eq 0 ]; then echo "  [PASS] $1"; pass=$((pass+1)); else echo "  [FAIL] $1"; fail=$((fail+1)); fi; }
can() { [ "$(kubectl auth can-i "$@" 2>/dev/null)" = "yes" ]; }

echo "Question 10 — CustomResourceDefinitions"

# ---------- CRDs untouched ----------
crds=$(kubectl get crd -o json | jq -c '[.items[] | select(.spec.group|test("k8spatterns"))
        | {n:.metadata.name, g:.spec.group, v:[.spec.versions[] | .name], sn:(.spec.names.shortNames//[]),
           req:(.spec.versions[0].schema.openAPIV3Schema.properties.spec.required//[])}] | sort_by(.n)')
expected='[{"n":"backups.ops.k8spatterns.com","g":"ops.k8spatterns.com","v":["v1alpha1"],"sn":[],"req":[]},{"n":"configwatchers.k8spatterns.com","g":"k8spatterns.com","v":["v1"],"sn":["cw"],"req":["configMap","podSelector"]},{"n":"configwatchers.k8spatterns.io","g":"k8spatterns.io","v":["v1"],"sn":[],"req":[]},{"n":"webapps.k8spatterns.com","g":"k8spatterns.com","v":["v1"],"sn":[],"req":[]}]'
[ "$crds" = "$expected" ]
check "the four CRDs are unchanged (versions, short names, required fields)" $?

# ---------- 1. crds.txt ----------
f=course/10/crds.txt
got=$( [ -f "$f" ] && sed -e 's#^customresourcedefinition\.apiextensions\.k8s\.io/##' -e 's/[[:space:]]//g' "$f" | grep -v '^$' | sort | paste -sd, )
[ "$got" = "configwatchers.k8spatterns.com,webapps.k8spatterns.com" ]
check "$f lists exactly configwatchers.k8spatterns.com and webapps.k8spatterns.com ($got)" $?

# ---------- 2. podselector.txt ----------
f=course/10/podselector.txt
d=$( [ -f "$f" ] && tr -s ' \n\t' ' ' < "$f")
grep -q "used for selecting the Pods to restart when the watched ConfigMap changes" <<<"$d" && ! grep -qi "deprecated" <<<"$d" \
  && grep -q "podSelector" <<<"$d"
check "$f holds the kubectl explain output of ConfigWatcher.spec.podSelector (k8spatterns.com)" $?

# ---------- 3. the ConfigWatcher ----------
cw=$(kubectl -n "$NS" get configwatchers.k8spatterns.com web-watcher -o json 2>/dev/null); cw=${cw:-'{}'}
jq -e '.apiVersion=="k8spatterns.com/v1"' <<<"$cw" >/dev/null
check "ConfigWatcher enceladus/web-watcher exists (k8spatterns.com/v1)" $?
jq -e '.spec.configMap=="webapp-config"' <<<"$cw" >/dev/null
check "web-watcher watches ConfigMap webapp-config" $?
jq -e '.spec.podSelector=={"app":"webapp"}' <<<"$cw" >/dev/null
check "web-watcher podSelector is {app: webapp}" $?
kubectl create --dry-run=server -f course/10/web-watcher.yaml -o name >/dev/null 2>&1 \
  || kubectl apply --dry-run=server -f course/10/web-watcher.yaml >/dev/null 2>&1
check "course/10/web-watcher.yaml is fixed (passes server-side validation)" $?
n=$(kubectl get configwatchers.k8spatterns.io -A -o name 2>/dev/null | wc -l)
[ "$n" -eq 0 ]
check "no ConfigWatcher created in the decoy group k8spatterns.io" $?

# ---------- 4. RBAC via aggregation ----------
ok=0
for v in get list watch; do can "$v" configwatchers.k8spatterns.com -n "$NS" --as=auditor || ok=1; done
check "auditor can get/list/watch configwatchers.k8spatterns.com in enceladus" $ok

# real read as auditor
kubectl -n "$NS" get configwatchers.k8spatterns.com --as=auditor >/dev/null 2>&1
check "'kubectl get configwatchers --as=auditor' works in enceladus" $?

# every holder of view: a fresh subject bound to view elsewhere (temp binding, removed afterwards)
kubectl create namespace q10-probe >/dev/null 2>&1
kubectl -n q10-probe create rolebinding probe-view --clusterrole=view --user=q10-probe >/dev/null 2>&1
sleep 1
can list configwatchers.k8spatterns.com -n q10-probe --as=q10-probe
check "any other subject bound to view can list configwatchers too (aggregated into view)" $?
kubectl delete namespace q10-probe --wait=false >/dev/null 2>&1

kubectl get clusterrole view -o json | jq -e '.aggregationRule.clusterRoleSelectors[0].matchLabels["rbac.authorization.k8s.io/aggregate-to-view"]=="true"' >/dev/null
check "ClusterRole view still aggregates via its aggregationRule" $?

kubectl get rolebinding -n "$NS" -o json | jq -e '[.items[]] | length==1 and .[0].metadata.name=="auditor-view" and .[0].roleRef.name=="view" and .[0].subjects==[{"apiGroup":"rbac.authorization.k8s.io","kind":"User","name":"auditor"}]' >/dev/null \
  && ! kubectl get clusterrolebinding -o json | jq -e '[.items[] | select(any(.subjects[]?; .name=="auditor"))] | length>0' >/dev/null
check "no new bindings for auditor; RoleBinding auditor-view unchanged" $?

ok=0
for v in create update patch delete deletecollection; do can "$v" configwatchers.k8spatterns.com -n "$NS" --as=auditor && ok=1; done
check "auditor has no write access to configwatchers" $ok

ok=0
can get configwatchers.k8spatterns.io -n "$NS" --as=auditor && ok=1
can get webapps.k8spatterns.com -n "$NS" --as=auditor && ok=1
can get backups.ops.k8spatterns.com -n "$NS" --as=auditor && ok=1
check "auditor cannot read other custom resources (webapps, k8spatterns.io, ops.k8spatterns.com)" $ok

echo; echo "Score: $pass/$((pass+fail))"
[ "$fail" -eq 0 ] && echo "RESULT: PASS" || echo "RESULT: FAIL"
