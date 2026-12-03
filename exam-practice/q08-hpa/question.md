# Question 8 — Weight: 6%

> **Context**
> You must connect to the correct host. Failure to do so may result in a zero score.
> `[candidate@base] $ ssh cka-node08`
> *(Practice note: just use your local cluster — run `./setup.sh` first.)*

---

**Task**

The Deployment `api` in namespace `himalia` should scale automatically with
its CPU load. An autoscaler was configured for it earlier, but it has never
changed the number of replicas.

1. Configure the container `api` of Deployment `api` to request `50m` CPU.

2. Create a HorizontalPodAutoscaler named `api` in namespace `himalia` that
   targets Deployment `api` with:
   - minimum `2` and maximum `6` replicas
   - a target average CPU utilization of `60%`
   - a scale-down stabilization window of `120` seconds

3. Make sure `api` is the **only** HorizontalPodAutoscaler that targets
   Deployment `api`.

> **Note**
> - Do not modify the `command` of the container `api`.
> - metrics-server is already installed in the cluster.
