# Question 9 — Weight: 7%

> **Context**
> You must connect to the correct host. Failure to do so may result in a zero score.
> `[candidate@base] $ ssh cka-node09`
> *(Practice note: just use your local cluster — run `./setup.sh` first.)*

---

**Task**

The application `web` is managed with Kustomize. Its base is in
`course/9/base`, and the development environment in namespace `io-dev` was
deployed straight from that base.

Create a Kustomize overlay for production in `course/9/overlays/prod` that
uses `course/9/base` and makes the following changes:

1. All resources are deployed into namespace `io`.
2. All resources, **and the Pods** of Deployment `web`, have the label `env: prod`.
3. Deployment `web` runs `3` replicas.
4. Container `web` uses the image `busybox:1.37`.
5. In the generated ConfigMap `web-config`, the key `GREETING` has the value
   `hello-prod`. All other keys keep their values from the base.

Write the fully rendered output of the overlay to
`course/9/prod-manifest.yaml`.

Deploy the overlay to the cluster. The Service `web` in namespace `io` must
answer HTTP requests with `hello-prod`.

> **Note**
> - Do not modify any file in `course/9/base`.
> - Do not modify any resource in namespace `io-dev`.
> - Do not disable the hash suffix of the generated ConfigMap.
> - Do not copy the base manifests into the overlay.
