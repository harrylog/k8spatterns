# Solution — Question 6 (Service selector/targetPort + Ingress)

> Inspired by the **Service Discovery** pattern (Kubernetes Patterns, ch. 13,
> `behavioral/ServiceDiscovery/`). The chapter walks through the ways of
> reaching Pods: a Service selects Pods by **labels** and gives them a stable
> virtual IP and DNS name; an **Ingress** is the HTTP entry point from outside
> that routes by host and path to those Services (see `ingress.yml` and
> `ingress-with-dispatch.yml` there).

---

## 1. Understanding the problem

### How a request travels

```
client ──HTTP Host: shop.callisto.local──▶ Traefik (Ingress controller, kube-system)
                                            │ matches Ingress rules: host + path
                       ┌────────────────────┴───────────────────┐
                 path / (Prefix)                          path /api (Prefix)
                       ▼                                        ▼
              Service webshop :80                     Service webshop-api :8081
              selector ──picks Pods by labels──▶      selector app=webshop-api
                       │ targetPort                             │
                       ▼                                        ▼
         Pods app=webshop,track=stable :8080           Pod app=webshop-api :8081
```

A Service is just **a label query plus a port mapping**. The EndpointSlice
controller keeps a list of the *Ready* Pods whose labels match the selector.
kube-proxy (or Traefik, which reads endpoints directly) sends traffic to
`podIP:targetPort`.

### Fault 1: the selector is too broad

```bash
kubectl -n callisto get svc webshop -o wide                 # SELECTOR app=webshop
kubectl -n callisto get pods --show-labels
```

```
webshop-…          app=webshop,track=stable     ← Deployment webshop (2 Pods)
webshop-canary-…   app=webshop,track=canary     ← Deployment webshop-canary
webshop-api-…      app=webshop-api
```

`app=webshop` matches **both** the stable and the canary Pods, so about one
request in three ends up on `canary v2`: "answered by the wrong version".
Look at what the Deployment itself uses to find its own Pods:

```bash
kubectl -n callisto get deploy webshop -o jsonpath='{.spec.selector.matchLabels}'
# {"app":"webshop","track":"stable"}
```

That's exactly the label set the Service needs.

> **Equality-based only.** A Service `spec.selector` is a plain map: every
> key/value must match (AND). It **doesn't** support `matchExpressions` /
> `NotIn`, so "everything except canary" can't be written. You must select the
> positive label `track: stable`.

### Fault 2: wrong targetPort

```yaml
ports:
- name: http
  port: 80          # what clients connect to (the Service's ClusterIP:80)
  targetPort: 80    # ✗ where traffic is sent on the Pod; nothing listens on 80
```

The containers listen on **8080** (`containerPort: 8080`, named `http`).
`port` and `targetPort` are different things:

```
client → ClusterIP:port(80) ──kube-proxy DNAT──▶ podIP:targetPort(8080)
```

How to see it quickly:

```bash
kubectl -n callisto describe svc webshop      # TargetPort: 80/TCP, Endpoints: …:80
kubectl -n callisto get pod <pod> -o jsonpath='{.spec.containers[0].ports}'
```

The endpoints listed `…:80` while the Pods listen on `8080`: connection refused,
i.e. "requests fail".

> Note the endpoints are **not empty**. Empty endpoints means a selector
> problem; endpoints that exist but refuse connections means a port problem.
> Here you have both kinds of fault at once.

### Ingress basics

- An Ingress does nothing on its own. An **Ingress controller** (Traefik on
  k3s) watches Ingress objects and configures itself. `ingressClassName`
  says which controller should handle it (`kubectl get ingressclass`).
- `host` limits the rule to requests with that `Host:` header. Requests for
  other hosts don't match it (Traefik answers **404**).
- `pathType`:

| pathType | `/` matches | `/api` matches |
|---|---|---|
| `Prefix` | `/`, `/index.html`, `/anything/…` | `/api`, `/api/`, `/api/x`, but **not** `/apix` |
| `Exact` | only `/` | only `/api` |
| `ImplementationSpecific` | controller-dependent | controller-dependent |

When several paths match, the **longest** prefix wins, so `/api/…` goes to
`webshop-api` even though `/` matches too. The order of the paths in YAML
doesn't matter.

---

## 2. The solution

### Step 1: fix the Service

```bash
kubectl -n callisto edit svc webshop
```

Change only the `selector` and `targetPort`. The whole `spec` after editing
(fields such as `clusterIP` that the API server added stay as they are, so leave
them alone):

```yaml
spec:
  ports:
  - name: http
    port: 80
    protocol: TCP
    targetPort: http        # or 8080; "http" = the container port's name
  selector:
    app: webshop
    track: stable
```

`selector:` sits directly under `spec:` (2 spaces), its keys under it at 4
spaces. In vim: `/selector`, then `o` opens a line below `app: webshop`; type
`track: stable` with the same indentation.

Or as one command:

```bash
kubectl -n callisto patch svc webshop --type=json -p='[
  {"op":"replace","path":"/spec/selector","value":{"app":"webshop","track":"stable"}},
  {"op":"replace","path":"/spec/ports/0/targetPort","value":8080}]'
```

Verify:

```bash
kubectl -n callisto get endpointslice -l kubernetes.io/service-name=webshop
# two endpoints, port 8080: the two stable Pods' IPs
kubectl -n callisto get pod -l app=webshop,track=stable -o wide   # compare the IPs

kubectl run t --rm -it --image=busybox:stable --restart=Never -- \
  sh -c 'for i in 1 2 3 4 5 6; do wget -qO- -T 2 http://webshop.callisto; done'
# 6 × "webshop stable v1 …", never "canary"
```

### Step 2: create the Ingress

The fastest way is imperative:

```bash
kubectl -n callisto create ingress webshop --class=traefik \
  --rule="shop.callisto.local/*=webshop:80" \
  --rule="shop.callisto.local/api*=webshop-api:8081"
```

In `--rule`, a trailing `*` means `pathType: Prefix`; without it you get
`Exact`. So `/*` → path `/` Prefix, and `/api*` → path `/api` Prefix. **Always
check the result** with `kubectl get ingress webshop -o yaml`.

Or declaratively (equivalent, and handy to copy from the docs):

```yaml
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: webshop
  namespace: callisto
spec:
  ingressClassName: traefik
  rules:
  - host: shop.callisto.local
    http:
      paths:
      - path: /
        pathType: Prefix
        backend:
          service:
            name: webshop
            port:
              number: 80
      - path: /api
        pathType: Prefix
        backend:
          service:
            name: webshop-api
            port:
              number: 8081
```

```bash
kubectl apply -f webshop-ingress.yaml
kubectl -n callisto describe ingress webshop     # both backends listed with Pod IPs
```

Test through Traefik:

```bash
kubectl -n kube-system get svc traefik           # ClusterIP / EXTERNAL-IP
kubectl run t --rm -it --image=curlimages/curl:8.11.1 --restart=Never -- sh -c '
  T=http://traefik.kube-system.svc.cluster.local
  curl -s -H "Host: shop.callisto.local" $T/
  curl -s -H "Host: shop.callisto.local" $T/index.html
  curl -s -H "Host: shop.callisto.local" $T/api/
  curl -s -o /dev/null -w "%{http_code}\n" -H "Host: nope.local" $T/'
# webshop stable v1 … / webshop stable v1 … / webshop api ok / 404
```

From your laptop you can also run
`curl -H "Host: shop.callisto.local" http://192.168.0.102/` (the node IP is the
Traefik LoadBalancer address on k3s).

> Why `/api/` with a slash in the test: the backend is busybox `httpd`, which
> answers `/api` with a 302 redirect to `/api/`. The Ingress still routes
> both to `webshop-api`; that's just how the app behaves.

---

## 3. Why

- **`track: stable` in the selector**: it's the only label that tells stable
  and canary Pods apart, and the task forbids relabelling. The Deployment's
  own `spec.selector` is the reliable source of "the Pods of this
  Deployment".
- **Not `pod-template-hash`**: it does select only stable Pods, but it changes
  with every rollout. After the next image update the Service would match
  nothing.
- **`targetPort: http` (named port)**: it survives a container port change,
  because only the Pod spec needs to change. `8080` is equally valid here.
- **`ingressClassName` field rather than the annotation**:
  `kubernetes.io/ingress.class` is deprecated; the field is the standard
  since `networking.k8s.io/v1`.
- **`Prefix` on `/`**: otherwise only the bare `/` is routed and every real
  page (`/index.html`, `/css/…`) gets a 404.

---

## 4. Other ways to solve it

| Approach | Valid? | Notes |
|---|---|---|
| selector `app: webshop, track: stable` | ✅ | best: same as the Deployment's selector |
| selector `track: stable` only | ✅ here | works, but fragile: any other app with `track: stable` would match too |
| selector incl. `pod-template-hash` | ⚠️ | passes now, breaks on the next rollout |
| relabel the canary Pods / scale canary to 0 | ❌ | forbidden by the Note |
| `targetPort: 8080` vs `targetPort: http` | ✅ both | named port is more robust |
| create a new Service (e.g. `webshop-stable`) and point the Ingress at it | ❌ | task says fix Service `webshop`, and the Ingress must use `webshop` |
| `kubectl expose deploy webshop --port=80 --target-port=8080` after deleting the Service | ✅ | `expose` copies the Deployment's selector (`app=webshop,track=stable`), a quick fix. Keep the name `webshop`. |
| `kubectl create ingress` with `--rule=host/=svc:80` (no `*`) | ❌ | gives `pathType: Exact`; `/index.html` → 404 |
| Ingress without `host` | ❌ | rule would match every hostname, not just `shop.callisto.local` |

`kubectl expose` is worth knowing for the exam: it builds the selector from the
Deployment for you.

```bash
kubectl -n callisto delete svc webshop
kubectl -n callisto expose deploy webshop --name=webshop --port=80 --target-port=8080
```

---

## 5. Common mistakes

1. **Fixing only the port.** Traffic now works but about ⅓ goes to the canary.
   Always compare `kubectl get endpointslice` IPs with the Pod IPs.
2. **Fixing only the selector.** Endpoints look right, but the connections are
   refused on port 80.
3. **Confusing `port` and `targetPort`**, e.g. setting `port: 8080`. The
   Service must stay on port 80 for clients and for the Ingress backend.
4. **Using `matchLabels`/`matchExpressions` in a Service.** Services only
   have the flat `selector:` map; `kubectl apply` rejects the rest as unknown fields.
5. **`--rule` without `*`** in `kubectl create ingress`, which gives `Exact`.
6. **Wrong backend port**: the Ingress points to the **Service** port (80 /
   8081), not the container port (8080).
7. **Forgetting `--class` / `ingressClassName`.** On clusters without a default
   IngressClass, no controller picks up the Ingress and it silently does
   nothing (no ADDRESS in `kubectl get ingress`).
8. **Testing with `curl http://shop.callisto.local`** without DNS. Send the
   `Host:` header to the controller's address instead.

---

## 6. Docs to bookmark

- Service (selectors, port vs targetPort, named ports):
  https://kubernetes.io/docs/concepts/services-networking/service/
- Debug Services (the checklist: endpoints, ports, DNS):
  https://kubernetes.io/docs/tasks/debug/debug-application/debug-service/
- Ingress (rules, pathType, examples):
  https://kubernetes.io/docs/concepts/services-networking/ingress/
- `kubectl create ingress` reference:
  https://kubernetes.io/docs/reference/kubectl/generated/kubectl_create/kubectl_create_ingress/
- Labels and selectors:
  https://kubernetes.io/docs/concepts/overview/working-with-objects/labels/
