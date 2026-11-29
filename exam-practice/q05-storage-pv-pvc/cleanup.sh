#!/usr/bin/env bash
kubectl delete namespace titan --ignore-not-found --wait=true
kubectl delete pv ledger-pv archive-pv --ignore-not-found
# remove the data left on the node (Retain policy)
kubectl -n default run q05-wipe --rm -i --restart=Never --image=busybox:stable \
  --overrides='{"spec":{"containers":[{"name":"q05-wipe","image":"busybox:stable","command":["rm","-rf","/host/titan"],"volumeMounts":[{"name":"h","mountPath":"/host"}]}],"volumes":[{"name":"h","hostPath":{"path":"/srv"}}]}}' \
  >/dev/null 2>&1 || true
