#!/usr/bin/env bash
# Builds the starting state for Question 8. Safe to re-run (resets the task).
set -euo pipefail

NS=himalia
kubectl delete namespace "$NS" --ignore-not-found --wait=true >/dev/null
kubectl create namespace "$NS" >/dev/null

kubectl apply -f - >/dev/null <<'YAML'
apiVersion: apps/v1
kind: Deployment
metadata:
  name: api
  namespace: himalia
  labels: {app: api}
spec:
  replicas: 1
  selector:
    matchLabels: {app: api}
  template:
    metadata:
      labels: {app: api}
    spec:
      terminationGracePeriodSeconds: 5
      containers:
      - name: api
        image: busybox:stable
        command: ["sh", "-c", "mkdir -p /www && echo api ok > /www/index.html && exec httpd -f -p 8080 -h /www"]
        ports:
        - containerPort: 8080
---
apiVersion: v1
kind: Service
metadata:
  name: api
  namespace: himalia
spec:
  selector: {app: api}
  ports:
  - port: 80
    targetPort: 8080
---
apiVersion: autoscaling/v1
kind: HorizontalPodAutoscaler
metadata:
  name: api-v1
  namespace: himalia
spec:
  scaleTargetRef:
    apiVersion: apps/v1
    kind: Deployment
    name: api
  minReplicas: 1
  maxReplicas: 3
  targetCPUUtilizationPercentage: 80
YAML
kubectl -n "$NS" rollout status deploy/api --timeout=90s >/dev/null
echo "Setup complete for Question 8 (namespace: himalia)."
