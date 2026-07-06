# East-West Gateway MetalLB Chaos Test

This runbook tests how BFF traffic behaves when the `api-dc1` East-West Gateway
LoadBalancer address becomes unavailable or moves to another node.

The lab topology is:

- client cluster: `bff-dc1`
- local API provider cluster: `api-dc1`
- remote API provider cluster: `api-dc2`
- test service: `helloworld.default.svc.cluster.local:5000`
- `api-dc1` East-West Gateway VIP: `172.20.255.23`
- `api-dc2` East-West Gateway VIP: `172.20.255.43`

Run commands from the repository root.

```bash
export CTX_BFF=kind-bff-dc1
export CTX_API_DC1=kind-api-dc1
export CTX_API_DC2=kind-api-dc2
export SERVICE_HOST=helloworld.default.svc.cluster.local
export SERVICE_SHORT=helloworld
export SERVICE_PORT=5000
```

## 1. Baseline Checks

Verify that the providers and remote discovery are healthy.

```bash
kubectl --context "$CTX_API_DC1" -n default get pods -l app=helloworld -o wide
kubectl --context "$CTX_API_DC2" -n default get pods -l app=helloworld -o wide

istioctl remote-clusters --context "$CTX_BFF"
```

Verify that the client proxy sees both remote gateway endpoints.

```bash
istioctl --context "$CTX_BFF" proxy-config endpoints deploy/curl.default \
  --cluster "outbound|${SERVICE_PORT}||${SERVICE_HOST}"
```

Verify normal traffic from `bff-dc1`.

```bash
kubectl --context "$CTX_BFF" -n default exec deploy/curl -c curl -- \
  sh -c 'for i in $(seq 1 10); do curl -sS http://helloworld:5000/hello; done'
```

Without a locality failover policy, responses may come from both `dc1` and
`dc2`. With locality failover enabled, healthy traffic from `bff-dc1` should
prefer `dc1`.

## 2. Optional Fast-Fail Policy

If the `api-dc1` East-West Gateway VIP is blackholed, Envoy can wait on TCP
connect timeout before retrying another endpoint. Apply this policy in
`bff-dc1` when the test goal is fast client-side failover to `dc2`.

```bash
kubectl --context "$CTX_BFF" apply -f - <<'EOF'
apiVersion: networking.istio.io/v1
kind: DestinationRule
metadata:
  name: helloworld-locality-failover
  namespace: default
spec:
  host: helloworld.default.svc.cluster.local
  trafficPolicy:
    connectionPool:
      tcp:
        connectTimeout: 500ms
    loadBalancer:
      localityLbSetting:
        enabled: true
        failover:
        - from: dc1
          to: dc2
    outlierDetection:
      consecutiveGatewayErrors: 1
      consecutive5xxErrors: 1
      interval: 1s
      baseEjectionTime: 30s
      maxEjectionPercent: 100
---
apiVersion: networking.istio.io/v1
kind: VirtualService
metadata:
  name: helloworld-fast-fail
  namespace: default
spec:
  hosts:
  - helloworld.default.svc.cluster.local
  - helloworld
  http:
  - timeout: 3s
    retries:
      attempts: 3
      perTryTimeout: 1s
      retryOn: connect-failure,refused-stream,reset,5xx,gateway-error
    route:
    - destination:
        host: helloworld.default.svc.cluster.local
        port:
          number: 5000
EOF
```

## 3. Find the MetalLB L2 Holder Node

MetalLB records which speaker currently advertises a LoadBalancer service in a
`ServiceL2Status` resource.

```bash
kubectl --context "$CTX_API_DC1" get servicel2statuses.metallb.io -A -o wide
```

For the East-West Gateway only:

```bash
export L2_NODE="$(
  kubectl --context "$CTX_API_DC1" get servicel2statuses.metallb.io \
    -n metallb-system \
    -l metallb.io/service-name=istio-eastwestgateway,metallb.io/service-namespace=istio-eastwestgateway \
    -o jsonpath='{.items[0].status.node}'
)"

echo "$L2_NODE"
```

If the output is empty, no MetalLB speaker is currently advertising the service.
Check the speaker DaemonSet first:

```bash
kubectl --context "$CTX_API_DC1" -n metallb-system get daemonset speaker -o wide
kubectl --context "$CTX_API_DC1" -n metallb-system get pods -o wide
```

## 4. Scenario A: Stop All MetalLB Speakers in dc1

This simulates a MetalLB control-plane/data-plane failure in `api-dc1`. The
LoadBalancer service object keeps its `EXTERNAL-IP`, but no node advertises the
VIP at L2.

Inject failure:

```bash
kubectl --context "$CTX_API_DC1" -n metallb-system patch daemonset speaker \
  --type=merge \
  -p '{"spec":{"template":{"spec":{"nodeSelector":{"failure-test":"metallb-dc1"}}}}}'

kubectl --context "$CTX_API_DC1" -n metallb-system get pods -o wide
```

Run traffic from `bff-dc1`:

```bash
kubectl --context "$CTX_BFF" -n default exec deploy/curl -c curl -- \
  sh -c 'for i in $(seq 1 20); do date +%H:%M:%S; time curl -sS --max-time 5 http://helloworld:5000/hello; done'
```

Expected behavior:

- without the fast-fail policy, requests can hang until TCP/connect timeouts;
- with the fast-fail policy, requests should fail over to `dc2` much faster;
- `api-dc1` may still appear in Istio endpoint discovery because the Kubernetes
  Service and gateway endpoint have not been removed.

Restore:

```bash
kubectl --context "$CTX_API_DC1" -n metallb-system patch daemonset speaker \
  --type=json \
  -p='[{"op":"remove","path":"/spec/template/spec/nodeSelector/failure-test"}]'

kubectl --context "$CTX_API_DC1" -n metallb-system rollout status daemonset/speaker
kubectl --context "$CTX_API_DC1" get servicel2statuses.metallb.io -A -o wide
```

## 5. Scenario B: Stop the Node Advertising the dc1 VIP

This simulates loss of the node currently announcing the `api-dc1` East-West
Gateway VIP. Unlike Scenario A, other MetalLB speakers remain alive and should
elect another node to advertise the same VIP.

Find the current holder:

```bash
export L2_NODE="$(
  kubectl --context "$CTX_API_DC1" get servicel2statuses.metallb.io \
    -n metallb-system \
    -l metallb.io/service-name=istio-eastwestgateway,metallb.io/service-namespace=istio-eastwestgateway \
    -o jsonpath='{.items[0].status.node}'
)"

echo "$L2_NODE"
```

Do not stop the control-plane node for this test. If `L2_NODE` is
`api-dc1-control-plane`, use Scenario A instead or repeat after MetalLB elects a
worker node.

Inject failure:

```bash
docker stop "$L2_NODE"
```

Watch MetalLB elect a new holder:

```bash
watch -n 1 "kubectl --context $CTX_API_DC1 get servicel2statuses.metallb.io -A -o wide"
```

Run traffic from `bff-dc1` during the node outage:

```bash
kubectl --context "$CTX_BFF" -n default exec deploy/curl -c curl -- \
  sh -c 'for i in $(seq 1 30); do date +%H:%M:%S; time curl -sS --max-time 5 http://helloworld:5000/hello; done'
```

Expected behavior:

- short disruption while the old L2 advertisement disappears;
- MetalLB should move `172.20.255.23` to another `api-dc1` node;
- traffic should return to `dc1` after the VIP is advertised again;
- if the client hits the blackholed VIP during convergence, the fast-fail policy
  bounds request latency and allows retry to `dc2`.

Restore the node:

```bash
docker start "$L2_NODE"

kubectl --context "$CTX_API_DC1" get nodes
kubectl --context "$CTX_API_DC1" -n metallb-system rollout status daemonset/speaker
kubectl --context "$CTX_API_DC1" get servicel2statuses.metallb.io -A -o wide
```

## 6. Cleanup Optional Fast-Fail Policy

If the fast-fail policy was applied only for the test, remove it after the run.

```bash
kubectl --context "$CTX_BFF" -n default delete virtualservice helloworld-fast-fail
kubectl --context "$CTX_BFF" -n default delete destinationrule helloworld-locality-failover
```

## Notes

- `ServiceL2Status` reflects the MetalLB speaker/node selected for L2
  advertisement. It can be absent while all speakers are down.
- Stopping all speakers tests MetalLB outage and creates a blackholed VIP.
- Stopping only the allocated node tests MetalLB L2 failover between nodes.
- Istio locality failover is not instantaneous for blackholed TCP endpoints
  unless client-side timeout and retry policy are configured.
