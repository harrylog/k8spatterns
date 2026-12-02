#!/usr/bin/env bash
# Grades Question 7.
set -uo pipefail
cd "$(dirname "$0")"
NS=amalthea
C=course/7                  # answer files, relative to this folder
pass=0; fail=0
check() { if [ "$2" -eq 0 ]; then echo "  [PASS] $1"; pass=$((pass+1)); else echo "  [FAIL] $1"; fail=$((fail+1)); fi; }

echo "Question 7 — LimitRange / ResourceQuota / PriorityClass"

# ---------- 1. blocker ----------
b=$({ tr -d "[:space:]" < "$C/blocker"; } 2>/dev/null | tr '[:upper:]' '[:lower:]')
[[ "$b" =~ ^limitranges?/amalthea-limits$ ]]
check "$C/blocker names LimitRange/amalthea-limits" $?

# ---------- constraints ----------
lr=$(kubectl -n "$NS" get limitrange amalthea-limits -o json 2>/dev/null); lr=${lr:-'{}'}
jq -e '.spec.limits == [{"type":"Container","max":{"memory":"512Mi"},"default":{"memory":"128Mi"},
       "defaultRequest":{"memory":"64Mi","cpu":"50m"}}]' <<<"$lr" >/dev/null
check "LimitRange amalthea-limits unchanged" $?
q=$(kubectl -n "$NS" get resourcequota amalthea-quota -o json 2>/dev/null); q=${q:-'{}'}
jq -e '.spec.hard == {"pods":"6","requests.cpu":"1","requests.memory":"1280Mi","limits.memory":"2Gi"}' <<<"$q" >/dev/null
check "ResourceQuota amalthea-quota unchanged" $?
[ "$(kubectl -n "$NS" get limitrange,resourcequota -o name | wc -l)" -eq 2 ]
check "no additional LimitRange/ResourceQuota created in $NS" $?

# ---------- 2. ingest resources ----------
dep=$(kubectl -n "$NS" get deploy ingest -o json 2>/dev/null); dep=${dep:-'{}'}
jq -e '.spec.template.spec.containers[] | select(.name=="ingest") | .resources
       | (.requests.cpu | IN("100m","0.1")) and .requests.memory=="256Mi" and .limits.memory=="512Mi"' <<<"$dep" >/dev/null
check "container ingest: requests 100m CPU / 256Mi memory, limit 512Mi memory" $?
jq -e '.spec.replicas==3
       and ([.spec.template.spec.containers[].name] == ["ingest","metrics"])
       and (.spec.template.spec.containers[] | select(.name=="metrics")
            | (.resources // {}) == {} and .command[2]=="trap '"'"'exit 0'"'"' TERM; while true; do sleep 60 & wait $!; done")
       and (.spec.template.spec.containers[] | select(.name=="ingest") | .command[2] | contains("ingest batch"))' <<<"$dep" >/dev/null
check "replicas, commands and the metrics container unchanged" $?

# rollout really finished: 3 updated+ready Pods, no Pods of an old ReplicaSet left
ok=1
for _ in $(seq 1 45); do
  dep=$(kubectl -n "$NS" get deploy ingest -o json 2>/dev/null); dep=${dep:-'{}'}
  if jq -e '.status.observedGeneration == .metadata.generation and .status.updatedReplicas==3
            and .status.readyReplicas==3 and .status.replicas==3' <<<"$dep" >/dev/null; then ok=0; break; fi
  sleep 2
done
check "Deployment ingest fully rolled out: 3/3 updated and Ready" $ok

pods=$(kubectl -n "$NS" get pod -l app=ingest -o json)
jq -e '[.items[] | select(.metadata.deletionTimestamp==null and .status.phase=="Running")] | length == 3' <<<"$pods" >/dev/null
check "exactly 3 ingest Pods Running" $?

# ---------- 3. PriorityClass ----------
pc=$(kubectl get priorityclass amalthea-high -o json 2>/dev/null); pc=${pc:-'{}'}
jq -e '.value==100000 and (.globalDefault // false)==false and .preemptionPolicy=="Never"' <<<"$pc" >/dev/null
check "PriorityClass amalthea-high: value 100000, not global default, preemptionPolicy Never" $?
jq -e '.spec.template.spec.priorityClassName=="amalthea-high"' <<<"$dep" >/dev/null
check "Deployment ingest uses priorityClassName amalthea-high" $?
jq -e '[.items[] | select(.metadata.deletionTimestamp==null and .status.phase=="Running")]
       | length==3 and all(.[]; .spec.priority==100000 and .spec.preemptionPolicy=="Never")' <<<"$pods" >/dev/null
check "running ingest Pods have priority 100000 (admission applied the class)" $?
rp=$(kubectl -n "$NS" get pod -l app=reporter -o json)
jq -e '[.items[] | select(.status.phase=="Running" and (.spec.priorityClassName // "")=="" )] | length==1' <<<"$rp" >/dev/null
check "Deployment reporter still running, without a PriorityClass" $?

# ---------- 4. pods.sh ----------
ok=1
if [ -s "$C/pods.sh" ]; then
  out=$(cd /tmp && bash "$OLDPWD/$C/pods.sh" 2>/dev/null)
  all=$(kubectl -n "$NS" get pod -o json | jq -r '.items[] | "\(.metadata.name) \(.spec.priorityClassName // "<none>") \(.spec.containers[0].resources.requests.memory // "<none>")"' | sort)
  got=$(tail -n +2 <<<"$out" | awk '{print $1, $2, $3}' | sort)
  [ "$(head -1 <<<"$out" | awk '{print $1, $2, $3}')" = "NAME PRIORITY_CLASS MEM_REQUEST" ] \
    && [ "$got" = "$all" ] && grep -q 'custom-columns' "$C/pods.sh" && ok=0
fi
check "$C/pods.sh prints NAME, PRIORITY_CLASS, MEM_REQUEST for all Pods in $NS (custom-columns)" $ok

echo; echo "Score: $pass/$((pass+fail))"
[ "$fail" -eq 0 ] && echo "RESULT: PASS" || echo "RESULT: FAIL"
