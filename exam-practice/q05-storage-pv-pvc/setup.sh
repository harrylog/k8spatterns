#!/usr/bin/env bash
# Builds the starting state for Question 5. Safe to re-run (resets the task).
set -euo pipefail

NS=titan

kubectl delete namespace "$NS" --ignore-not-found --wait=true >/dev/null
kubectl delete pv ledger-pv archive-pv --ignore-not-found --wait=true >/dev/null
kubectl create namespace "$NS" >/dev/null

# Wipe the node directories from earlier attempts (Retain leaves data behind).
kubectl -n "$NS" apply -f - >/dev/null <<'YAML'
apiVersion: v1
kind: Pod
metadata:
  name: wipe
spec:
  restartPolicy: Never
  containers:
  - name: wipe
    image: busybox:stable
    command: ["sh", "-c", "rm -rf /host/ledger /host/archive; mkdir -p /host/archive; echo 'archived 2025 ledgers' > /host/archive/README"]
    volumeMounts:
    - name: host
      mountPath: /host
  volumes:
  - name: host
    hostPath:
      path: /srv/titan
      type: DirectoryOrCreate
YAML
kubectl -n "$NS" wait --for=jsonpath='{.status.phase}'=Succeeded pod/wipe --timeout=90s >/dev/null
kubectl -n "$NS" delete pod wipe --wait=true >/dev/null

kubectl apply -f - >/dev/null <<'YAML'
apiVersion: v1
kind: PersistentVolume
metadata:
  name: archive-pv
  labels:
    tier: archive
spec:
  capacity:
    storage: 512Mi
  accessModes:
  - ReadWriteOnce
  persistentVolumeReclaimPolicy: Retain
  storageClassName: manual
  hostPath:
    path: /srv/titan/archive
    type: Directory
---
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: ledger-data
  namespace: titan
spec:
  storageClassName: manual
  accessModes:
  - ReadWriteMany
  resources:
    requests:
      storage: 500Mi
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: ledger
  namespace: titan
  labels:
    app: ledger
spec:
  replicas: 1
  strategy:
    type: Recreate
  selector:
    matchLabels:
      app: ledger
  template:
    metadata:
      labels:
        app: ledger
    spec:
      containers:
      - name: ledger
        image: busybox:stable
        command: ["sh", "-c"]
        args:
        - |
          echo "$(date +%T) start $(hostname)" >> /var/ledger/ledger.log
          while true; do
            echo "$(date +%T) tick" >> /var/ledger/ledger.log
            sleep 10
          done
        volumeMounts:
        - name: data
          mountPath: /var/ledger
      volumes:
      - name: data
        persistentVolumeClaim:
          claimName: ledger-data
YAML

# Wait until the Pod exists (it will stay Pending: that's the task)
for _ in $(seq 1 30); do
  [ -n "$(kubectl -n "$NS" get pod -l app=ledger -o name 2>/dev/null)" ] && break
  sleep 1
done
echo "Setup complete for Question 5 (namespace: titan)."
