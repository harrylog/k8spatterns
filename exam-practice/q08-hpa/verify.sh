#!/usr/bin/env bash
# Grades Question 8.
set -uo pipefail
NS=himalia
pass=0; fail=0
check() { if [ "$2" -eq 0 ]; then echo "  [PASS] $1"; pass=$((pass+1)); else echo "  [FAIL] $1"; fail=$((fail+1)); fi; }
running_pods() { kubectl -n "$NS" get pod -l app=api -o json | jq -r '.items[]
  | select(.metadata.deletionTimestamp==null and .status.phase=="Running") | .metadata.name'; }

echo "Question 8 — HorizontalPodAutoscaler"

# ---------- Deployment ----------
dep=$(kubectl -n "$NS" get deploy api -o json 2>/dev/null); dep=${dep:-'{}'}
jq -e '.spec.template.spec.containers[] | select(.name=="api") | .resources.requests.cpu | IN("50m","0.05")' <<<"$dep" >/dev/null
check "container api requests 50m CPU" $?
jq -e '.spec.template.spec.containers[] | select(.name=="api") | .command[2] | contains("httpd -f -p 8080")' <<<"$dep" >/dev/null
check "container api command unchanged" $?

# ---------- HPA spec ----------
hpa=$(kubectl -n "$NS" get hpa.v2.autoscaling api -o json 2>/dev/null); hpa=${hpa:-'{}'}
jq -e '.spec.scaleTargetRef.kind=="Deployment" and .spec.scaleTargetRef.name=="api"' <<<"$hpa" >/dev/null
check "HPA himalia/api targets Deployment api" $?
jq -e '.spec.minReplicas==2 and .spec.maxReplicas==6' <<<"$hpa" >/dev/null
check "HPA api: minReplicas 2, maxReplicas 6" $?
jq -e '(.spec.metrics|length)==1 and .spec.metrics[0].type=="Resource" and .spec.metrics[0].resource.name=="cpu"
       and .spec.metrics[0].resource.target.type=="Utilization" and .spec.metrics[0].resource.target.averageUtilization==60' <<<"$hpa" >/dev/null
check "HPA api: target average CPU utilization 60%" $?
jq -e '.spec.behavior.scaleDown.stabilizationWindowSeconds==120' <<<"$hpa" >/dev/null
check "HPA api: scale-down stabilization window 120s" $?

n=$(kubectl -n "$NS" get hpa.v2.autoscaling -o json | jq '[.items[] | select(.spec.scaleTargetRef.name=="api" and .spec.scaleTargetRef.kind=="Deployment")] | length')
[ "$n" -eq 1 ] && ! kubectl -n "$NS" get hpa api-v1 >/dev/null 2>&1
check "api is the only HPA targeting Deployment api (api-v1 removed)" $?

# ---------- behaviour ----------
# no point waiting on behaviour if there is no HPA "api" at all
if ! jq -e '.kind=="HorizontalPodAutoscaler"' <<<"$hpa" >/dev/null; then
  for d in "HPA is active and reports current CPU utilization" \
           "HPA scaled Deployment api up to at least minReplicas (2 Ready Pods)" \
           "under CPU load the HPA scales api beyond 2 replicas" "replicas never exceed maxReplicas 6"; do
    check "$d (no HPA api)" 1
  done
  echo; echo "Score: $pass/$((pass+fail))"; echo "RESULT: FAIL"; exit 0
fi

echo "  ... waiting up to 90s for the HPA to read CPU metrics"
ok=1
for _ in $(seq 1 45); do
  hpa=$(kubectl -n "$NS" get hpa.v2.autoscaling api -o json 2>/dev/null); hpa=${hpa:-'{}'}
  jq -e 'any(.status.conditions[]?; .type=="ScalingActive" and .status=="True")
         and any(.status.currentMetrics[]?; .resource.name=="cpu" and (.resource.current.averageUtilization|type)=="number")' <<<"$hpa" >/dev/null \
    && { ok=0; break; }
  sleep 2
done
check "HPA is active and reports current CPU utilization" $ok
active=$ok

ok=1
for _ in $(seq 1 30); do
  r=$(kubectl -n "$NS" get deploy api -o jsonpath='{.status.readyReplicas}' 2>/dev/null)
  [ "${r:-0}" -ge 2 ] && { ok=0; break; }
  sleep 2
done
check "HPA scaled Deployment api up to at least minReplicas (2 Ready Pods)" $ok

if [ "$active" -ne 0 ]; then
  check "under CPU load the HPA scales api beyond 2 replicas (skipped: HPA not active)" 1
  check "replicas never exceed maxReplicas 6 (skipped)" 1
  echo; echo "Score: $pass/$((pass+fail))"; echo "RESULT: FAIL"; exit 0
fi
echo "  ... generating CPU load in the api Pods (up to 120s)"
pids=()
for p in $(running_pods); do
  kubectl -n "$NS" exec "$p" -c api -- timeout 120 sh -c 'while :; do :; done' >/dev/null 2>&1 &
  pids+=($!)
done
ok=1; max=0
for _ in $(seq 1 60); do
  r=$(kubectl -n "$NS" get deploy api -o jsonpath='{.spec.replicas}' 2>/dev/null); r=${r:-0}
  [ "$r" -gt "$max" ] && max=$r
  [ "$r" -gt 2 ] && { ok=0; sleep 20; r=$(kubectl -n "$NS" get deploy api -o jsonpath='{.spec.replicas}'); [ "$r" -gt "$max" ] && max=$r; break; }
  sleep 2
done
kill "${pids[@]}" 2>/dev/null; wait 2>/dev/null
for p in $(running_pods); do kubectl -n "$NS" exec "$p" -c api -- pkill -f 'while :' >/dev/null 2>&1; done
check "under CPU load the HPA scales api beyond 2 replicas (reached $max)" $ok
[ "$max" -le 6 ]; check "replicas never exceed maxReplicas 6" $?

echo; echo "Score: $pass/$((pass+fail))"
[ "$fail" -eq 0 ] && echo "RESULT: PASS" || echo "RESULT: FAIL"
