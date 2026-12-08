#!/usr/bin/env bash
cd "$(dirname "$0")"
kubectl delete namespace enceladus --ignore-not-found
for cr in $(kubectl get clusterrole -o json | jq -r '.items[] | select(any(.rules[]?; any(.apiGroups[]?; test("k8spatterns")))) | .metadata.name'); do
  kubectl delete clusterrole "$cr"
done
kubectl delete crd configwatchers.k8spatterns.com webapps.k8spatterns.com \
  backups.ops.k8spatterns.com configwatchers.k8spatterns.io --ignore-not-found
rm -rf course/10
