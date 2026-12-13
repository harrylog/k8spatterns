# Question 11 — Weight: 7%

> **Context**
> You must connect to the correct host. Failure to do so may result in a zero score.
> `[candidate@base] $ ssh cka-node11`
> *(Practice note: just use your local cluster. Run `./setup.sh` first. Setup
> changes your node, so run `./cleanup.sh` when you're done, or new Pods
> elsewhere in the cluster may not start.)*

---

**Task**

Several workloads in namespace `rhea` are not running.

1. Deployment `report-api` should run 2 replicas, but none of its Pods are
   running. Fix the Deployment so that both replicas are Running. Its Pods must
   still be restricted to nodes with SSD disks.

2. Deployment `batch-runner` should run 3 replicas, but only one of them is
   running. Fix the Deployment so that all 3 replicas are Running on the
   current cluster. The replicas must still be spread across different nodes
   whenever that is possible.

3. Create a Pod named `disk-probe` in namespace `rhea` using image
   `busybox:stable` with the command `sleep 3600`. The Pod may only be scheduled
   onto nodes whose label `k8spatterns.io/disk` has the value `ssd` or `nvme`.
   The Pod must be Running.

> **Note**
> - Do not modify any Node: do not add, change or remove node labels or taints.
> - Do not use `nodeName`.
> - Do not change the replica count of any Deployment.
> - Do not modify anything in namespace `rhea-staging`.
