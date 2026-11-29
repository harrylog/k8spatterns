# Question 5 — Weight: 7%

> **Context**
> You must connect to the correct host. Failure to do so may result in a zero score.
> `[candidate@base] $ ssh cka-node05`
> *(Practice note: just use your local cluster — run `./setup.sh` first.)*

---

**Task**

The Deployment `ledger` in namespace `titan` cannot start. Its Pod stays in
`Pending` because the PersistentVolumeClaim `ledger-data` it uses is not bound.

1. Create a PersistentVolume named `ledger-pv` with:
   - capacity `1Gi`
   - access mode `ReadWriteOnce`
   - reclaim policy `Retain`
   - StorageClass name `manual`
   - a `hostPath` volume at `/srv/titan/ledger`

2. Fix the PersistentVolumeClaim `ledger-data` in namespace `titan` so that it
   is **Bound to `ledger-pv`**. The claim must keep the name `ledger-data`,
   request `500Mi` of storage and use access mode `ReadWriteOnce`.

3. Make sure the Pod of Deployment `ledger` is `Running`, and that the data it
   writes to `/var/ledger` is kept when the Pod is deleted and recreated.

> **Note**
> - Do not modify or delete the existing PersistentVolume `archive-pv`; it
>   must remain `Available`.
> - Do not modify the Deployment `ledger`.
> - Do not create a StorageClass.
