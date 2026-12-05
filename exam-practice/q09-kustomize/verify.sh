#!/usr/bin/env bash
# Grades Question 9.
set -uo pipefail
cd "$(dirname "$0")"
NS=io
OV=course/9/overlays/prod
pass=0; fail=0
check() { if [ "$2" -eq 0 ]; then echo "  [PASS] $1"; pass=$((pass+1)); else echo "  [FAIL] $1"; fail=$((fail+1)); fi; }
to_json() { kubectl create --dry-run=client -o json -f - 2>/dev/null | jq -s '[.[] | if .kind=="List" then .items[] else . end]' 2>/dev/null; }

echo "Question 9 — Kustomize overlay"

# ---------- base untouched ----------
sha256sum --quiet -c .base.sha256 >/dev/null 2>&1 && [ "$(ls course/9/base | wc -l)" -eq 3 ]
check "files in course/9/base are unchanged" $?

# ---------- overlay builds ----------
build=""
if [ -f "$OV/kustomization.yaml" ] || [ -f "$OV/kustomization.yml" ] || [ -f "$OV/Kustomization" ]; then
  build=$(kubectl kustomize "$OV" 2>/dev/null | to_json)
fi
build=${build:-'[]'}
build=$(jq '[.[] | select(.kind!="Namespace")]' <<<"$build")
jq -e 'length==3' <<<"$build" >/dev/null
check "overlay $OV builds (Deployment, Service, ConfigMap)" $?
grep -rqsE '\.\./\.\./base/?' "$OV"/kustomization.y*ml "$OV"/Kustomization 2>/dev/null
check "overlay uses ../../base as a resource (no copied manifests)" $?
jq -e 'length>0 and all(.[]; .metadata.namespace=="io")' <<<"$build" >/dev/null
check "overlay output: every object in namespace io" $?
jq -e 'length>0 and all(.[]; .metadata.labels.env=="prod")' <<<"$build" >/dev/null
check "overlay output: every object labelled env=prod" $?
bcm=$(jq -r '.[] | select(.kind=="ConfigMap") | .metadata.name' <<<"$build")

# ---------- live objects ----------
dep=$(kubectl -n "$NS" get deploy web -o json 2>/dev/null); dep=${dep:-'{}'}
jq -e '.spec.replicas==3' <<<"$dep" >/dev/null
check "Deployment io/web has 3 replicas" $?
jq -e '.metadata.labels.env=="prod" and .spec.template.metadata.labels.env=="prod"' <<<"$dep" >/dev/null
check "Deployment io/web and its Pod template carry env=prod" $?
jq -e '.spec.template.spec.containers[]? | select(.name=="web") | .image=="busybox:1.37"' <<<"$dep" >/dev/null
check "container web uses image busybox:1.37" $?
jq -e '.spec.template.spec.containers[]? | select(.name=="web") | .command[2] | contains("httpd -f -p 8080")' <<<"$dep" >/dev/null
check "container web command unchanged" $?

cmname=$(jq -r '[.spec.template.spec.containers[]? | select(.name=="web") | .envFrom[]?.configMapRef.name // empty][0] // ""' <<<"$dep" 2>/dev/null)
[[ "$cmname" =~ ^web-config-[a-z0-9]{10}$ ]]
check "Deployment references a hash-suffixed web-config ConfigMap ($cmname)" $?
cm=$(kubectl -n "$NS" get cm "${cmname:-none}" -o json 2>/dev/null); cm=${cm:-'{}'}
jq -e '.data.GREETING=="hello-prod" and .data.LOG_LEVEL=="debug" and (.data|length)==2' <<<"$cm" >/dev/null
check "ConfigMap $cmname: GREETING=hello-prod, LOG_LEVEL=debug (base value kept)" $?
jq -e '.metadata.labels.env=="prod"' <<<"$cm" >/dev/null
check "ConfigMap $cmname labelled env=prod" $?
[ -n "$bcm" ] && [ "$bcm" = "$cmname" ]
check "live Deployment matches the overlay build (applied from the overlay)" $?

svc=$(kubectl -n "$NS" get svc web -o json 2>/dev/null); svc=${svc:-'{}'}
jq -e '.metadata.labels.env=="prod"' <<<"$svc" >/dev/null
check "Service io/web labelled env=prod" $?

# wait for the rollout to settle: 3 Ready pods on the right image + config
ok=1
for i in $(seq 1 30); do
  n=$(kubectl -n "$NS" get pod -l app=web -o json 2>/dev/null | jq --arg cm "$cmname" '[.items[]
      | select(.metadata.deletionTimestamp==null and .metadata.labels.env=="prod")
      | select(.spec.containers[] | select(.name=="web") | .image=="busybox:1.37")
      | select(any(.spec.containers[].envFrom[]?; .configMapRef.name==$cm))
      | select(any(.status.conditions[]?; .type=="Ready" and .status=="True"))] | length')
  [ "${n:-0}" -eq 3 ] && { ok=0; break; }; sleep 2
done
check "3 Ready Pods running busybox:1.37 with the prod ConfigMap" $ok

ep=$(kubectl -n "$NS" get endpointslice -l kubernetes.io/service-name=web -o json 2>/dev/null \
     | jq '[.items[].endpoints[]? | select(.conditions.ready)] | length' 2>/dev/null)
[ "${ep:-0}" -eq 3 ]
check "Service io/web has 3 ready endpoints" $?

pod=$(kubectl -n "$NS" get pod -l app=web -o json 2>/dev/null | jq -r '[.items[]
      | select(.metadata.deletionTimestamp==null and .status.phase=="Running")][0].metadata.name // empty')
out=$( [ -n "$pod" ] && kubectl -n "$NS" exec "$pod" -c web -- wget -qO- -T 2 http://web 2>/dev/null)
[ "$out" = "hello-prod" ]
check "http://web in namespace io answers 'hello-prod'" $?

# ---------- rendered manifest file ----------
rf=course/9/prod-manifest.yaml
rend=$( [ -s "$rf" ] && to_json < "$rf"); rend=${rend:-'[]'}
rend=$(jq '[.[] | select(.kind!="Namespace")]' <<<"$rend")
jq -e 'length==3 and all(.[]; .metadata.namespace=="io" and .metadata.labels.env=="prod")
       and any(.[]; .kind=="Deployment" and .spec.replicas==3)
       and any(.[]; .kind=="ConfigMap" and .data.GREETING=="hello-prod")' <<<"$rend" >/dev/null
check "$rf holds the rendered prod manifests" $?

# ---------- dev environment untouched ----------
ddep=$(kubectl -n io-dev get deploy web -o json 2>/dev/null); ddep=${ddep:-'{}'}
dpod=$(kubectl -n io-dev get pod -l app=web -o json 2>/dev/null | jq -r '[.items[]
      | select(.metadata.deletionTimestamp==null and .status.phase=="Running")][0].metadata.name // empty')
dout=$( [ -n "$dpod" ] && kubectl -n io-dev exec "$dpod" -- wget -qO- -T 2 http://web 2>/dev/null)
jq -e '.spec.replicas==1 and (.metadata.labels.env==null)
       and (.spec.template.spec.containers[0].image=="busybox:stable")' <<<"$ddep" >/dev/null && [ "$dout" = "hello-dev" ]
check "namespace io-dev unchanged (1 replica, busybox:stable, answers hello-dev)" $?

echo; echo "Score: $pass/$((pass+fail))"
[ "$fail" -eq 0 ] && echo "RESULT: PASS" || echo "RESULT: FAIL"
