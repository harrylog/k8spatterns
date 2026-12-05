#!/usr/bin/env bash
# Builds the starting state for Question 9. Safe to re-run (resets the task).
set -euo pipefail
cd "$(dirname "$0")"

for ns in io io-dev; do kubectl delete namespace "$ns" --ignore-not-found --wait=true >/dev/null; done
rm -rf course/9 .base.sha256
mkdir -p course/9/base

cat > course/9/base/kustomization.yaml <<'YAML'
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
resources:
- deployment.yaml
- service.yaml
labels:
- pairs:
    app: web
  includeSelectors: true
configMapGenerator:
- name: web-config
  literals:
  - GREETING=hello-dev
  - LOG_LEVEL=debug
YAML

cat > course/9/base/deployment.yaml <<'YAML'
apiVersion: apps/v1
kind: Deployment
metadata:
  name: web
spec:
  replicas: 1
  template:
    spec:
      terminationGracePeriodSeconds: 2
      containers:
      - name: web
        image: busybox:stable
        command: ["sh", "-c", "mkdir -p /www && echo \"$GREETING\" > /www/index.html && exec httpd -f -p 8080 -h /www"]
        envFrom:
        - configMapRef:
            name: web-config
        ports:
        - containerPort: 8080
YAML

cat > course/9/base/service.yaml <<'YAML'
apiVersion: v1
kind: Service
metadata:
  name: web
spec:
  ports:
  - port: 80
    targetPort: 8080
YAML

sha256sum course/9/base/* > .base.sha256

# the "dev" environment already runs straight from the base
kubectl create namespace io-dev >/dev/null
kubectl kustomize course/9/base | kubectl apply -n io-dev -f - >/dev/null
kubectl -n io-dev rollout status deploy/web --timeout=90s >/dev/null
echo "Setup complete for Question 9 (base in course/9/base, dev env in namespace io-dev)."
