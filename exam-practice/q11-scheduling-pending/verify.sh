#!/usr/bin/env bash
# Grades Question 11.
set -uo pipefail
cd "$(dirname "$0")"
NS=rhea
pass=0; fail=0
check() { if [ "$2" -eq 0 ]; then echo "  [PASS] $1"; pass=$((pass+1)); else echo "  [FAIL] $1"; fail=$((fail+1)); fi; }
NODE=$(kubectl get nodes -o jsonpath='{.items[0].metadata.name}')

echo "Question 11 — Scheduling: Pending Pods"

# Wait (up to 40 s) for the Deployments to settle so a just-applied fix is graded fairly.
settled() {
  kubectl -n "$NS" get deploy "$1" -o json 2>/dev/null | jq -e '
    .status.observedGeneration == .metadata.generation and
    (.status.updatedReplicas // 0) == .spec.replicas and
    (.status.readyReplicas // 0) == .spec.replicas and
    (.status.replicas // 0) == .spec.replicas' >/dev/null
}
for i in $(seq 1 40); do
  settled report-api && settled batch-runner \
    && [ "$(kubectl -n $NS get pod disk-probe -o jsonpath='{.status.phase}' 2>/dev/null)" = Running ] && break
  sleep 1
done

# ---------- node untouched ----------
node=$(kubectl get node "$NODE" -o json)
jq -e '.metadata.labels["k8spatterns.io/disk"]=="ssd"
       and (.metadata.labels | has("disktype") | not)
       and (.metadata.labels | has("disk") | not)' <<<"$node" >/dev/null
check "node labels unchanged (k8spatterns.io/disk=ssd, no disktype/disk label added)" $?
jq -e '[.spec.taints[]? | select(.key=="dedicated")] == [{"key":"dedicated","value":"rhea","effect":"NoSchedule"}]' <<<"$node" >/dev/null
check "node taint dedicated=rhea:NoSchedule still present" $?

# helper: Running, non-terminating Pods of app $1 that use the current template
running_pods() {
  kubectl -n "$NS" get pod -l app="$1" -o json | jq '[.items[] | select(.metadata.deletionTimestamp==null and .status.phase=="Running")] | length'
}

# ---------- 1. report-api ----------
d=$(kubectl -n "$NS" get deploy report-api -o json 2>/dev/null || echo '{}')
jq -e '.spec.replicas==2' <<<"$d" >/dev/null
check "report-api replicas still 2" $?
settled report-api && [ "$(running_pods report-api)" -eq 2 ]
check "report-api: 2/2 replicas Running and Ready (current template)" $?
kubectl -n "$NS" get pod -l app=report-api -o json | jq -e '[.items[] | select(.status.phase=="Pending")] | length==0' >/dev/null
check "report-api: no Pending Pods left" $?
jq -e '.spec.template.spec as $s |
  ( ($s.nodeSelector // {})["k8spatterns.io/disk"] == "ssd" ) or
  ( ($s.affinity.nodeAffinity.requiredDuringSchedulingIgnoredDuringExecution.nodeSelectorTerms // []) as $t
    | ($t|length) > 0 and all($t[]; any(.matchExpressions[]?; .key=="k8spatterns.io/disk" and .operator=="In" and .values==["ssd"])) )' <<<"$d" >/dev/null
check "report-api is still restricted to SSD nodes (k8spatterns.io/disk=ssd)" $?
jq -e '(.spec.template.spec.nodeName // "") == ""' <<<"$d" >/dev/null
check "report-api does not use nodeName" $?

# ---------- 2. batch-runner ----------
d=$(kubectl -n "$NS" get deploy batch-runner -o json 2>/dev/null || echo '{}')
jq -e '.spec.replicas==3' <<<"$d" >/dev/null
check "batch-runner replicas still 3" $?
settled batch-runner && [ "$(running_pods batch-runner)" -eq 3 ]
check "batch-runner: 3/3 replicas Running and Ready" $?
jq -e '(.spec.template.spec.affinity.podAntiAffinity.requiredDuringSchedulingIgnoredDuringExecution // []) | length==0' <<<"$d" >/dev/null
check "batch-runner has no hard (required) pod anti-affinity left" $?
jq -e '.spec.template.spec as $s |
  any(($s.affinity.podAntiAffinity.preferredDuringSchedulingIgnoredDuringExecution // [])[];
      .podAffinityTerm.topologyKey=="kubernetes.io/hostname"
      and (.podAffinityTerm.labelSelector.matchLabels.app=="batch-runner"
           or any(.podAffinityTerm.labelSelector.matchExpressions[]?; .key=="app" and .operator=="In" and (.values|index("batch-runner")))))
  or
  any(($s.topologySpreadConstraints // [])[];
      .topologyKey=="kubernetes.io/hostname" and .whenUnsatisfiable=="ScheduleAnyway"
      and (.labelSelector.matchLabels.app=="batch-runner"
           or any(.labelSelector.matchExpressions[]?; .key=="app" and .operator=="In" and (.values|index("batch-runner")))))' <<<"$d" >/dev/null
check "batch-runner still prefers spreading across nodes (preferred anti-affinity or ScheduleAnyway spread)" $?

# ---------- 3. disk-probe ----------
p=$(kubectl -n "$NS" get pod disk-probe -o json 2>/dev/null || echo '{}')
jq -e '.status.phase=="Running" and .spec.containers[0].image=="busybox:stable"' <<<"$p" >/dev/null
check "Pod disk-probe is Running with image busybox:stable" $?
jq -e '[.spec.containers[0].command[]?, .spec.containers[0].args[]?] | join(" ") | test("sleep\\s+3600")' <<<"$p" >/dev/null
check "disk-probe runs 'sleep 3600'" $?
jq -e '(.spec.affinity.nodeAffinity.requiredDuringSchedulingIgnoredDuringExecution.nodeSelectorTerms // []) as $t
  | ($t|length) > 0
  and all($t[]; any(.matchExpressions[]?; .key=="k8spatterns.io/disk" and .operator=="In"))
  and ([$t[] | .matchExpressions[] | select(.key=="k8spatterns.io/disk" and .operator=="In") | .values[]] | unique) == ["nvme","ssd"]
  and ((.spec.nodeSelector // {}) | has("k8spatterns.io/disk") | not)' <<<"$p" >/dev/null
check "disk-probe uses required node affinity k8spatterns.io/disk In (ssd, nvme)" $?
# was nodeName set by the user (spec) rather than by the scheduler? A user-set nodeName skips the
# scheduler, so there is no PodScheduled condition with reason/message from default-scheduler.
kubectl -n "$NS" get events --field-selector involvedObject.name=disk-probe,reason=Scheduled -o json \
  | jq -e '.items | length > 0' >/dev/null
check "disk-probe was placed by the scheduler (no nodeName)" $?

# ---------- decoy ----------
s=$(kubectl -n rhea-staging get deploy report-api -o json 2>/dev/null || echo '{}')
jq -e '.metadata.generation==1 and .spec.template.spec.nodeSelector=={"disktype":"ssd"} and (.spec.template.spec.tolerations==null)' <<<"$s" >/dev/null
check "rhea-staging/report-api left untouched" $?

echo; echo "Score: $pass/$((pass+fail))"
[ "$fail" -eq 0 ] && echo "RESULT: PASS" || echo "RESULT: FAIL"
