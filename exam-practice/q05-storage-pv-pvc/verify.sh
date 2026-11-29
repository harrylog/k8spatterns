#!/usr/bin/env bash
# Grades Question 5.
set -uo pipefail

NS=titan
pass=0; fail=0
check() { if [ "$2" -eq 0 ]; then echo "  [PASS] $1"; pass=$((pass+1)); else echo "  [FAIL] $1"; fail=$((fail+1)); fi; }
running_pod() {   # name of a Running+Ready, non-terminating ledger Pod
  kubectl -n "$NS" get pod -l app=ledger -o json 2>/dev/null | jq -r '
    [.items[] | select(.metadata.deletionTimestamp == null and .status.phase == "Running"
                       and any(.status.containerStatuses[]?; .name == "ledger" and .ready))]
    | .[0].metadata.name // empty'
}
wait_pod() {      # wait up to $1 s for a Running ledger Pod other than $2
  for _ in $(seq 1 "$1"); do
    p=$(running_pod); [ -n "$p" ] && [ "$p" != "${2:-}" ] && { echo "$p"; return 0; }
    sleep 1
  done; return 1
}

echo "Question 5 — PersistentVolume / PersistentVolumeClaim"

# ---------- PersistentVolume ledger-pv ----------
pv=$(kubectl get pv ledger-pv -o json 2>/dev/null); pv=${pv:-'{}'}
jq -e '.kind=="PersistentVolume"' <<<"$pv" >/dev/null; check "PersistentVolume ledger-pv exists" $?
jq -e '(.spec.capacity.storage | IN("1Gi","1024Mi"))
       and .spec.accessModes == ["ReadWriteOnce"]
       and .spec.persistentVolumeReclaimPolicy == "Retain"
       and .spec.storageClassName == "manual"' <<<"$pv" >/dev/null
check "ledger-pv: 1Gi, ReadWriteOnce, Retain, storageClassName manual" $?
jq -e '(.spec.hostPath.path // "" | rtrimstr("/")) == "/srv/titan/ledger"' <<<"$pv" >/dev/null
check "ledger-pv uses hostPath /srv/titan/ledger" $?

# ---------- PVC ledger-data ----------
# binding can take one controller resync (~15 s); give it up to 30 s
for _ in $(seq 1 30); do
  pvc=$(kubectl -n "$NS" get pvc ledger-data -o json 2>/dev/null); pvc=${pvc:-'{}'}
  jq -e '.status.phase=="Bound"' <<<"$pvc" >/dev/null && break
  sleep 1
done
pv=$(kubectl get pv ledger-pv -o json 2>/dev/null); pv=${pv:-'{}'}
jq -e '.status.phase=="Bound" and .spec.volumeName=="ledger-pv"' <<<"$pvc" >/dev/null
check "PVC titan/ledger-data is Bound to ledger-pv" $?
jq -e '.spec.resources.requests.storage == "500Mi" and .spec.accessModes == ["ReadWriteOnce"]' <<<"$pvc" >/dev/null
check "ledger-data requests 500Mi with ReadWriteOnce" $?
jq -e --arg ns "$NS" '.spec.claimRef.name=="ledger-data" and .spec.claimRef.namespace==$ns' <<<"$pv" >/dev/null
check "ledger-pv claimRef points to titan/ledger-data" $?

# ---------- decoy ----------
apv=$(kubectl get pv archive-pv -o json 2>/dev/null); apv=${apv:-'{}'}
jq -e '.status.phase=="Available" and .spec.claimRef == null
       and .spec.capacity.storage=="512Mi" and .spec.storageClassName=="manual"
       and .spec.accessModes==["ReadWriteOnce"] and .metadata.labels.tier=="archive"
       and .spec.hostPath.path=="/srv/titan/archive"' <<<"$apv" >/dev/null
check "PersistentVolume archive-pv is unchanged and still Available" $?

# ---------- Deployment untouched ----------
dep=$(kubectl -n "$NS" get deploy ledger -o json 2>/dev/null); dep=${dep:-'{}'}
jq -e '.spec.replicas==1
       and any(.spec.template.spec.volumes[]?; .name=="data" and .persistentVolumeClaim.claimName=="ledger-data")
       and any(.spec.template.spec.containers[]?; .name=="ledger" and .image=="busybox:stable"
               and any(.volumeMounts[]?; .name=="data" and .mountPath=="/var/ledger")
               and (.args|join(" ")|contains("/var/ledger/ledger.log")))' <<<"$dep" >/dev/null
check "Deployment ledger unchanged (1 replica, volume uses claim ledger-data)" $?

# ---------- behaviour ----------
pod=$(wait_pod 60) ; check "a ledger Pod is Running and Ready" $?

ok=1
if [ -n "${pod:-}" ]; then
  marker="verify-$RANDOM$RANDOM"
  if kubectl -n "$NS" exec "$pod" -c ledger -- sh -c "echo $marker > /var/ledger/marker" 2>/dev/null; then
    kubectl -n "$NS" delete pod "$pod" --wait=false >/dev/null 2>&1
    echo "  ... deleted $pod, waiting for its replacement"
    if new=$(wait_pod 90 "$pod"); then
      got=$(kubectl -n "$NS" exec "$new" -c ledger -- cat /var/ledger/marker 2>/dev/null)
      starts=$(kubectl -n "$NS" exec "$new" -c ledger -- grep -c ' start ' /var/ledger/ledger.log 2>/dev/null)
      [ "$got" = "$marker" ] && [ "${starts:-0}" -ge 2 ] && ok=0
    fi
  fi
fi
check "data in /var/ledger survives Pod deletion" $ok

# the data must physically land in ledger-pv's directory on the node
ok=1
if [ "${marker:-}" ]; then
  kubectl -n "$NS" delete pod q05-check --ignore-not-found --wait=true >/dev/null 2>&1
  kubectl -n "$NS" apply -f - >/dev/null 2>&1 <<YAML
apiVersion: v1
kind: Pod
metadata:
  name: q05-check
spec:
  restartPolicy: Never
  containers:
  - name: c
    image: busybox:stable
    command: ["cat", "/host/ledger/marker"]
    volumeMounts: [{name: h, mountPath: /host, readOnly: true}]
  volumes: [{name: h, hostPath: {path: /srv/titan}}]
YAML
  kubectl -n "$NS" wait --for=jsonpath='{.status.phase}'=Succeeded pod/q05-check --timeout=60s >/dev/null 2>&1
  [ "$(kubectl -n "$NS" logs q05-check 2>/dev/null)" = "$marker" ] && ok=0
  kubectl -n "$NS" delete pod q05-check --wait=false >/dev/null 2>&1
fi
check "the data is stored on the node in /srv/titan/ledger" $ok

echo; echo "Score: $pass/$((pass+fail))"
[ "$fail" -eq 0 ] && echo "RESULT: PASS" || echo "RESULT: FAIL"
