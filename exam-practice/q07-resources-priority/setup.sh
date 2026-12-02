#!/usr/bin/env bash
# Builds the starting state for Question 7. Safe to re-run (resets the task).
set -euo pipefail
cd "$(dirname "$0")"

NS=amalthea
kubectl delete namespace "$NS" --ignore-not-found --wait=true >/dev/null
kubectl delete priorityclass amalthea-high --ignore-not-found >/dev/null
rm -rf course && mkdir -p course/7          # answer files (the exam would use /opt/course/7)
kubectl create namespace "$NS" >/dev/null

kubectl apply -f - >/dev/null <<'YAML'
apiVersion: v1
kind: LimitRange
metadata:
  name: amalthea-limits
  namespace: amalthea
spec:
  limits:
  - type: Container
    max:
      memory: 512Mi
    default:
      memory: 128Mi
    defaultRequest:
      memory: 64Mi
      cpu: 50m
---
apiVersion: v1
kind: ResourceQuota
metadata:
  name: amalthea-quota
  namespace: amalthea
spec:
  hard:
    pods: "6"
    requests.cpu: "1"
    requests.memory: 1280Mi
    limits.memory: 2Gi
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: reporter
  namespace: amalthea
  labels: {app: reporter}
spec:
  replicas: 1
  selector:
    matchLabels: {app: reporter}
  template:
    metadata:
      labels: {app: reporter}
    spec:
      containers:
      - name: reporter
        image: busybox:stable
        command: ["sh", "-c", "trap 'exit 0' TERM; while true; do echo report $(date +%T); sleep 30 & wait $!; done"]
YAML
kubectl -n "$NS" rollout status deploy/reporter --timeout=90s >/dev/null

# ingest: "last change" bumped the memory far above what the namespace allows
kubectl apply -f - >/dev/null <<'YAML'
apiVersion: apps/v1
kind: Deployment
metadata:
  name: ingest
  namespace: amalthea
  labels: {app: ingest}
spec:
  replicas: 3
  selector:
    matchLabels: {app: ingest}
  template:
    metadata:
      labels: {app: ingest}
    spec:
      containers:
      - name: ingest
        image: busybox:stable
        command: ["sh", "-c", "trap 'exit 0' TERM; while true; do echo ingest batch $(date +%T); sleep 10 & wait $!; done"]
        resources:
          requests:
            cpu: 100m
            memory: 600Mi
          limits:
            memory: 1Gi
      - name: metrics
        image: busybox:stable
        command: ["sh", "-c", "trap 'exit 0' TERM; while true; do sleep 60 & wait $!; done"]
YAML
sleep 3
echo "Setup complete for Question 7 (namespace: amalthea, answer dir: $(pwd)/course/7)."
