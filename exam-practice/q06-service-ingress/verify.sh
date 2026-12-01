#!/usr/bin/env bash
# Grades Question 6.
set -uo pipefail

NS=callisto
HOST=shop.callisto.local
pass=0; fail=0
check() { if [ "$2" -eq 0 ]; then echo "  [PASS] $1"; pass=$((pass+1)); else echo "  [FAIL] $1"; fail=$((fail+1)); fi; }

echo "Question 6 — Service selector/port + Ingress"

# throw-away curl client in its own namespace (tests DNS from outside callisto too)
CNS=q06-client
kubectl delete ns "$CNS" --ignore-not-found --wait=true >/dev/null 2>&1   # leftover from a previous run
kubectl create ns "$CNS" >/dev/null
kubectl -n "$CNS" run curl --image=curlimages/curl:8.11.1 --restart=Never --command -- sleep 3600 >/dev/null
kubectl -n "$CNS" wait --for=condition=Ready pod/curl --timeout=90s >/dev/null 2>&1
# fetch N URL [extra curl args…] → prints one body line per request
fetch() { local n=$1; shift
  kubectl -n "$CNS" exec curl -- sh -c "for i in \$(seq 1 $n); do curl -s -m 3 $* || echo CURL_FAIL; echo; done" 2>/dev/null | sed '/^$/d'; }

# ---------- Deployments untouched ----------
deps=$(kubectl -n "$NS" get deploy -o json)
jq -e '[.items[] | {n:.metadata.name, l:.spec.template.metadata.labels, r:.spec.replicas}]
       | (map(select(.n=="webshop"        and .l=={"app":"webshop","track":"stable"} and .r==2)) | length)==1
     and (map(select(.n=="webshop-canary" and .l=={"app":"webshop","track":"canary"} and .r==1)) | length)==1
     and (map(select(.n=="webshop-api"    and .l=={"app":"webshop-api"})) | length)==1' <<<"$deps" >/dev/null
check "Deployments and their Pod labels are unchanged" $?

# ---------- Service webshop ----------
svc=$(kubectl -n "$NS" get svc webshop -o json 2>/dev/null); svc=${svc:-'{}'}
jq -e 'any(.spec.ports[]?; .port==80)' <<<"$svc" >/dev/null
check "Service webshop still exposes port 80" $?

stable_ips=$(kubectl -n "$NS" get pod -l app=webshop,track=stable -o json | jq -c '[.items[] | select(.metadata.deletionTimestamp==null) | .status.podIP] | sort')
ok=1
for _ in $(seq 1 15); do
  ep_ips=$(kubectl -n "$NS" get endpointslice -l kubernetes.io/service-name=webshop -o json \
           | jq -c '[.items[].endpoints[]? | select(.conditions.ready) | .addresses[]] | sort')
  [ "$ep_ips" = "$stable_ips" ] && { ok=0; break; }
  sleep 1
done
check "Service webshop endpoints are exactly the 2 webshop (stable) Pods" $ok

out=$(fetch 20 "http://webshop.$NS.svc.cluster.local/")
[ "$(grep -c 'webshop stable v1' <<<"$out")" -eq 20 ]
check "20/20 requests to webshop.$NS.svc.cluster.local:80 answered by stable Pods" $?
grep -q 'webshop ' <<<"$out" && ! grep -q canary <<<"$out"
check "requests are answered and none reached the canary" $?

# ---------- Ingress ----------
ing=$(kubectl -n "$NS" get ingress webshop -o json 2>/dev/null); ing=${ing:-'{}'}
jq -e '.kind=="Ingress"' <<<"$ing" >/dev/null; check "Ingress callisto/webshop exists" $?
jq -e '(.spec.ingressClassName // .metadata.annotations["kubernetes.io/ingress.class"]) == "traefik"' <<<"$ing" >/dev/null
check "Ingress uses IngressClass traefik" $?
jq -e --arg h "$HOST" '
  [.spec.rules[]? | select(.host==$h) | .http.paths[]?] as $p
  | any($p[]; .path=="/"    and .pathType=="Prefix" and .backend.service.name=="webshop"     and .backend.service.port.number==80)
and any($p[]; (.path=="/api" or .path=="/api/") and .pathType=="Prefix" and .backend.service.name=="webshop-api" and .backend.service.port.number==8081)' <<<"$ing" >/dev/null
check "Ingress rules: $HOST  / → webshop:80, /api → webshop-api:8081 (Prefix)" $?

# real traffic through the Traefik controller
T="http://traefik.kube-system.svc.cluster.local"
ok=1
for _ in $(seq 1 15); do   # Traefik needs a moment to pick up a new Ingress
  r=$(fetch 1 -H "Host:$HOST" "$T/")
  grep -q 'webshop stable v1' <<<"$r" && { ok=0; break; }
  sleep 2
done
check "http://$HOST/ through Traefik is served by the stable webshop" $ok

out=$(fetch 6 -H "Host:$HOST" "$T/index.html")
[ "$(grep -c 'webshop stable v1' <<<"$out")" -eq 6 ]
check "http://$HOST/index.html (any path under /) also reaches webshop, never the canary" $?

r=$(fetch 1 -H "Host:$HOST" "$T/api/")
grep -q 'webshop api ok' <<<"$r"
check "http://$HOST/api/ is routed to webshop-api" $?

code=$(kubectl -n "$CNS" exec curl -- curl -s -m 3 -o /dev/null -w '%{http_code}' -H "Host: other.callisto.local" "$T/" 2>/dev/null)
jq -e '.kind=="Ingress"' <<<"$ing" >/dev/null && [ "$code" = "404" ]
check "requests for another host are not routed (rule is bound to $HOST)" $?

kubectl delete ns "$CNS" --wait=false >/dev/null 2>&1
echo; echo "Score: $pass/$((pass+fail))"
[ "$fail" -eq 0 ] && echo "RESULT: PASS" || echo "RESULT: FAIL"
