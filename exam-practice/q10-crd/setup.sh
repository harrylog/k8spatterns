#!/usr/bin/env bash
# Builds the starting state for Question 10. Safe to re-run (resets the task).
set -euo pipefail
cd "$(dirname "$0")"

kubectl delete namespace enceladus --ignore-not-found --wait=true >/dev/null
kubectl delete clusterrole -l q10=answer --ignore-not-found >/dev/null
# any ClusterRole the user created that references the q10 API groups
for cr in $(kubectl get clusterrole -o json | jq -r '.items[] | select(any(.rules[]?; any(.apiGroups[]?; test("k8spatterns")))) | .metadata.name'); do
  kubectl delete clusterrole "$cr" >/dev/null
done
kubectl delete crd configwatchers.k8spatterns.com webapps.k8spatterns.com \
  backups.ops.k8spatterns.com configwatchers.k8spatterns.io --ignore-not-found --wait=true >/dev/null
rm -rf course/10
mkdir -p course/10

kubectl apply -f - >/dev/null <<'YAML'
apiVersion: apiextensions.k8s.io/v1
kind: CustomResourceDefinition
metadata:
  name: configwatchers.k8spatterns.com
spec:
  scope: Namespaced
  group: k8spatterns.com
  names:
    kind: ConfigWatcher
    singular: configwatcher
    plural: configwatchers
    shortNames: [cw]
  versions:
  - name: v1
    served: true
    storage: true
    schema:
      openAPIV3Schema:
        type: object
        description: ConfigWatcher restarts Pods when the ConfigMap they use changes.
        properties:
          spec:
            type: object
            required: [configMap, podSelector]
            properties:
              configMap:
                type: string
                minLength: 1
                description: Name of the ConfigMap to monitor for changes.
              podSelector:
                type: object
                description: >-
                  Label selector (map of label key to value) used for selecting
                  the Pods to restart when the watched ConfigMap changes.
                additionalProperties:
                  type: string
    additionalPrinterColumns:
    - name: ConfigMap
      type: string
      jsonPath: .spec.configMap
    - name: PodSelector
      type: string
      jsonPath: .spec.podSelector
---
apiVersion: apiextensions.k8s.io/v1
kind: CustomResourceDefinition
metadata:
  name: webapps.k8spatterns.com
spec:
  scope: Namespaced
  group: k8spatterns.com
  names: {kind: WebApp, singular: webapp, plural: webapps}
  versions:
  - name: v1
    served: true
    storage: true
    schema:
      openAPIV3Schema:
        type: object
        properties:
          spec:
            type: object
            properties:
              image: {type: string}
              replicas: {type: integer, minimum: 0}
---
apiVersion: apiextensions.k8s.io/v1
kind: CustomResourceDefinition
metadata:
  name: backups.ops.k8spatterns.com
spec:
  scope: Namespaced
  group: ops.k8spatterns.com
  names: {kind: Backup, singular: backup, plural: backups}
  versions:
  - name: v1alpha1
    served: true
    storage: true
    schema:
      openAPIV3Schema:
        type: object
        x-kubernetes-preserve-unknown-fields: true
---
apiVersion: apiextensions.k8s.io/v1
kind: CustomResourceDefinition
metadata:
  name: configwatchers.k8spatterns.io
spec:
  scope: Namespaced
  group: k8spatterns.io
  names: {kind: ConfigWatcher, singular: configwatcher, plural: configwatchers}
  versions:
  - name: v1
    served: true
    storage: true
    schema:
      openAPIV3Schema:
        type: object
        properties:
          spec:
            type: object
            properties:
              configMap:
                type: string
                description: Legacy field, ignored.
              podSelector:
                type: object
                description: DEPRECATED legacy io API, do not use.
                additionalProperties: {type: string}
YAML
kubectl wait --for=condition=Established --timeout=30s \
  crd/configwatchers.k8spatterns.com crd/webapps.k8spatterns.com \
  crd/backups.ops.k8spatterns.com crd/configwatchers.k8spatterns.io >/dev/null

kubectl create namespace enceladus >/dev/null
kubectl -n enceladus create configmap webapp-config --from-literal=MESSAGE=hello >/dev/null
kubectl -n enceladus create deployment webapp --image=busybox:stable -- sh -c 'sleep 1d' >/dev/null
kubectl -n enceladus label deployment webapp app=webapp --overwrite >/dev/null
kubectl -n enceladus create rolebinding auditor-view --clusterrole=view --user=auditor >/dev/null

cat > course/10/web-watcher.yaml <<'YAML'
apiVersion: k8spatterns.com/v1beta1
kind: ConfigWatcher
metadata:
  name: web-watcher
  namespace: enceladus
spec:
  configmap: webapp-config
  podSelector: app=webapp
YAML

kubectl -n enceladus rollout status deploy/webapp --timeout=60s >/dev/null
echo "Setup complete for Question 10 (namespace enceladus, files in course/10)."
