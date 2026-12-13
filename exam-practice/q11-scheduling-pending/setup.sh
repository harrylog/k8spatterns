#!/usr/bin/env bash
# Builds the starting state for Question 11. Safe to re-run (resets the task).
set -euo pipefail
cd "$(dirname "$0")"

NODE=$(kubectl get nodes -o jsonpath='{.items[0].metadata.name}')

kubectl delete namespace rhea rhea-staging --ignore-not-found --wait=true >/dev/null

# Node: SSD label + dedicated taint. Remove labels a previous attempt may have added.
kubectl label node "$NODE" k8spatterns.io/disk=ssd --overwrite >/dev/null
kubectl label node "$NODE" disktype- disk- >/dev/null 2>&1 || true
kubectl taint node "$NODE" dedicated- >/dev/null 2>&1 || true
kubectl taint node "$NODE" dedicated=rhea:NoSchedule >/dev/null

kubectl create namespace rhea >/dev/null
kubectl create namespace rhea-staging >/dev/null

report_api() {
cat <<YAML
apiVersion: apps/v1
kind: Deployment
metadata:
  name: report-api
  namespace: $1
  labels:
    app: report-api
spec:
  replicas: 2
  selector:
    matchLabels:
      app: report-api
  template:
    metadata:
      labels:
        app: report-api
    spec:
      terminationGracePeriodSeconds: 2
      nodeSelector:
        disktype: ssd
      containers:
      - name: api
        image: busybox:stable
        command: ["sh", "-c", "mkdir -p /www && echo report-api > /www/index.html && httpd -f -p 8080 -h /www"]
        ports:
        - containerPort: 8080
YAML
}
report_api rhea | kubectl apply -f - >/dev/null
report_api rhea-staging | kubectl apply -f - >/dev/null

kubectl apply -f - >/dev/null <<'YAML'
apiVersion: apps/v1
kind: Deployment
metadata:
  name: batch-runner
  namespace: rhea
  labels:
    app: batch-runner
spec:
  replicas: 3
  selector:
    matchLabels:
      app: batch-runner
  template:
    metadata:
      labels:
        app: batch-runner
    spec:
      terminationGracePeriodSeconds: 2
      tolerations:
      - key: dedicated
        operator: Equal
        value: rhea
        effect: NoSchedule
      affinity:
        podAntiAffinity:
          requiredDuringSchedulingIgnoredDuringExecution:
          - labelSelector:
              matchLabels:
                app: batch-runner
            topologyKey: kubernetes.io/hostname
      containers:
      - name: runner
        image: busybox:stable
        command: ["sh", "-c", "while true; do echo processing batch; sleep 30; done"]
YAML

# wait for the single schedulable batch-runner replica
for i in $(seq 1 60); do
  r=$(kubectl -n rhea get deploy batch-runner -o jsonpath='{.status.readyReplicas}')
  [ "${r:-0}" -ge 1 ] && break
  sleep 1
done

echo "Setup complete for Question 11 (namespaces rhea, rhea-staging)."
echo "Node $NODE is now tainted dedicated=rhea:NoSchedule; run ./cleanup.sh when done."
