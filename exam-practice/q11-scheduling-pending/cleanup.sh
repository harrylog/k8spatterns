#!/usr/bin/env bash
cd "$(dirname "$0")"
NODE=$(kubectl get nodes -o jsonpath='{.items[0].metadata.name}')
kubectl delete namespace rhea rhea-staging --ignore-not-found
kubectl taint node "$NODE" dedicated- 2>/dev/null || true
kubectl label node "$NODE" k8spatterns.io/disk- disktype- disk- 2>/dev/null || true
