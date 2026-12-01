#!/usr/bin/env bash
# Builds the starting state for Question 6. Safe to re-run (resets the task).
set -euo pipefail

NS=callisto
kubectl delete namespace "$NS" --ignore-not-found --wait=true >/dev/null
kubectl create namespace "$NS" >/dev/null

kubectl apply -f - >/dev/null <<'YAML'
apiVersion: apps/v1
kind: Deployment
metadata:
  name: webshop
  namespace: callisto
  labels: {app: webshop}
spec:
  replicas: 2
  selector:
    matchLabels: {app: webshop, track: stable}
  template:
    metadata:
      labels: {app: webshop, track: stable}
    spec:
      containers:
      - name: web
        image: busybox:stable
        command: ["sh", "-c"]
        args:
        - mkdir -p /www && echo "webshop stable v1 $(hostname)" > /www/index.html && exec httpd -f -p 8080 -h /www
        ports:
        - name: http
          containerPort: 8080
        readinessProbe:
          tcpSocket: {port: http}
          periodSeconds: 2
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: webshop-canary
  namespace: callisto
  labels: {app: webshop}
spec:
  replicas: 1
  selector:
    matchLabels: {app: webshop, track: canary}
  template:
    metadata:
      labels: {app: webshop, track: canary}
    spec:
      containers:
      - name: web
        image: busybox:stable
        command: ["sh", "-c"]
        args:
        - mkdir -p /www && echo "webshop canary v2 $(hostname)" > /www/index.html && exec httpd -f -p 8080 -h /www
        ports:
        - name: http
          containerPort: 8080
        readinessProbe:
          tcpSocket: {port: http}
          periodSeconds: 2
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: webshop-api
  namespace: callisto
  labels: {app: webshop-api}
spec:
  replicas: 1
  selector:
    matchLabels: {app: webshop-api}
  template:
    metadata:
      labels: {app: webshop-api}
    spec:
      containers:
      - name: api
        image: busybox:stable
        command: ["sh", "-c"]
        args:
        - mkdir -p /www/api && echo "webshop api ok" > /www/api/index.html && exec httpd -f -p 8081 -h /www
        ports:
        - containerPort: 8081
        readinessProbe:
          tcpSocket: {port: 8081}
          periodSeconds: 2
---
apiVersion: v1
kind: Service
metadata:
  name: webshop
  namespace: callisto
spec:
  selector:
    app: webshop
  ports:
  - name: http
    port: 80
    targetPort: 80
---
apiVersion: v1
kind: Service
metadata:
  name: webshop-api
  namespace: callisto
spec:
  selector:
    app: webshop-api
  ports:
  - port: 8081
    targetPort: 8081
YAML

for d in webshop webshop-canary webshop-api; do
  kubectl -n "$NS" rollout status deploy/"$d" --timeout=120s >/dev/null
done
echo "Setup complete for Question 6 (namespace: callisto)."
