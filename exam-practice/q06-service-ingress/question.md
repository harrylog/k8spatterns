# Question 6 — Weight: 7%

> **Context**
> You must connect to the correct host. Failure to do so may result in a zero score.
> `[candidate@base] $ ssh cka-node06`
> *(Practice note: just use your local cluster — run `./setup.sh` first.)*

---

**Task**

In namespace `callisto`, the application `webshop` is exposed by the Service
`webshop` on port `80`. Clients report that requests to the Service either
fail or are answered by the wrong version of the application.

1. Fix the Service `webshop` so that it routes traffic on port `80` **only**
   to the Pods of the Deployment `webshop`.

2. Create an Ingress named `webshop` in namespace `callisto` using the
   IngressClass `traefik`, with the following rules for the host
   `shop.callisto.local`:

   | Path   | Path type | Backend Service | Port   |
   |--------|-----------|-----------------|--------|
   | `/`    | `Prefix`  | `webshop`       | `80`   |
   | `/api` | `Prefix`  | `webshop-api`   | `8081` |

After your changes, `http://shop.callisto.local/` must be served by the Pods
of Deployment `webshop`, and `http://shop.callisto.local/api/` by
`webshop-api`.

> **Note**
> - Do not modify, scale or delete any Deployment, and do not change the
>   labels of any Pod or Deployment.
> - The Deployment `webshop-canary` must not receive any traffic from the
>   Service `webshop` or the Ingress.
> - You can test the Ingress through the Traefik Service with
>   `curl -H "Host: shop.callisto.local" http://<traefik-address>/`.
