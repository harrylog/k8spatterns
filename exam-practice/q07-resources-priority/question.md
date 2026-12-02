# Question 7 — Weight: 8%

> **Context**
> You must connect to the correct host. Failure to do so may result in a zero score.
> `[candidate@base] $ ssh cka-node07`
> *(Practice note: just use your local cluster — run `./setup.sh` first.
> Wherever the task says `/opt/course/7/`, write to `course/7/` inside this
> question's folder instead.)*

---

**Task**

Team *Amalthea* reports that since the last change to Deployment `ingest` in
namespace `amalthea`, none of its Pods are running. The namespace is managed
by the platform team, which has put resource constraints in place there.

1. Find out what prevents the Pods of Deployment `ingest` from being created.
   Write the **kind** and **name** of the resource responsible into the file
   `/opt/course/7/blocker`, in the format `Kind/name`
   (e.g. `ConfigMap/app-config`).

2. Fix Deployment `ingest` so that all of its `3` replicas are running. The
   container `ingest` must request `100m` CPU and `256Mi` memory, and be
   limited to `512Mi` memory.

3. Create a PriorityClass named `amalthea-high` with value `100000`. It must
   **not** be the cluster-wide default and its Pods must **never preempt**
   other Pods. Configure Deployment `ingest` to use it. All Pods of `ingest`
   must end up running with this PriorityClass.

4. Write a command into `/opt/course/7/pods.sh` that lists **all** Pods in
   namespace `amalthea` with exactly these three columns, using `kubectl`
   custom columns:

   | Column           | Value                                        |
   |------------------|----------------------------------------------|
   | `NAME`           | Pod name                                     |
   | `PRIORITY_CLASS` | the Pod's PriorityClass name                 |
   | `MEM_REQUEST`    | memory request of the Pod's first container  |

> **Note**
> - Do not modify or delete the LimitRange or ResourceQuota in namespace
>   `amalthea`, and do not create new ones.
> - Do not change the number of replicas of `ingest`, the `command` of any
>   container, or anything about the container `metrics`.
> - Do not modify Deployment `reporter`.
> - The file `pods.sh` must work from any directory and regardless of the
>   current namespace of your kubeconfig context.
