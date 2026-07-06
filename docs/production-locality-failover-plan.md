# Production Locality Failover Plan

This plan enables local-first Istio routing between two existing production data
centers. It assumes running clusters and therefore treats topology labels as an
online change followed by targeted workload restarts.

Replace the placeholders before running commands:

```bash
export CTX_DC1=<kubectl-context-for-dc1>
export CTX_DC2=<kubectl-context-for-dc2>
export NS=<service-namespace>
export SERVICE=<kubernetes-service-name>
export SERVICE_PORT=<service-port>
export PROVIDER_WORKLOAD=<deployment-or-statefulset-name>
export CLIENT_WORKLOAD=<client-deployment-name>
export CLIENT_LABEL_SELECTOR=<label-selector-for-client-pods>
export APP_CONTAINER=<client-app-container-name>
export TEST_PATH=<provider-test-path>
export ORIGINAL_REPLICA_COUNT=<provider-original-replica-count>
```

## Important Multicluster Traffic Risk

Istio multicluster uses namespace sameness. If `dc1` and `dc2` both contain a
Kubernetes service with the same name and namespace, Istio treats it as one
combined mesh service. By default, sidecar clients can then load-balance across
endpoints from both data centers.

This affects mesh traffic that uses normal internal service names such as:

```text
<service>
<service>.<namespace>
<service>.<namespace>.svc.cluster.local
```

Before enabling remote discovery between production clusters with many matching
internal service names, make cross-DC traffic opt-in. The safer rollout model is:

1. make all services `clusterLocal` by default;
2. enable multicluster discovery;
3. explicitly mark only approved failover services as mesh-wide;
4. add locality failover policy for those approved services.

## BFF to API Migration Case

In the production topology, `bff-dc1` and `api-dc1` are separate clusters in `dc1`.
`bff` services currently call `api` services through a separate HA load balancer,
for example:

```properties
service.url=http://service-a.internal.lb.internal.com
```

This host is not a Kubernetes service host, so Istio namespace sameness does not
combine it with services from `api-dc1` or `api-dc2`. Enabling multicluster
discovery does not automatically rewrite this traffic to Kubernetes services.
Traffic using the existing LB DNS name continues to use the existing load
balancer.

The multicluster blast radius appears when a BFF integration is explicitly
migrated to a Kubernetes service host, for example:

```properties
service.url=http://service-a.api-namespace.svc.cluster.local:8080
```

or, only when BFF pods run in the same namespace as the API service:

```properties
service.url=http://service-a:8080
```

If `api-dc1` and `api-dc2` contain the same service name and namespace, that
Kubernetes service host becomes a combined mesh service with endpoints from both
API clusters.

For this topology, label regions as follows:

```text
bff-dc1 cluster nodes: topology.kubernetes.io/region=dc1
api-dc1 cluster nodes: topology.kubernetes.io/region=dc1
api-dc2 cluster nodes: topology.kubernetes.io/region=dc2
```

Then migrate one BFF integration at a time:

1. create the `DestinationRule` for the target API service;
2. verify `api-dc1` and `api-dc2` endpoint locality;
3. change one BFF `service.url` from the LB DNS name to the Kubernetes service
   host;
4. verify BFF traffic goes to `api-dc1` while healthy;
5. verify controlled failover to `api-dc2`;
6. repeat per service.

If there are no matching service names and namespaces between unrelated
clusters, and BFF still uses only LB DNS names, global `clusterLocal: true` is
not required for this specific blast-radius control. Keep the namespace
sameness audit in the rollout plan; use global `clusterLocal: true` when there
are matching internal service names that must not become cross-DC services.

## 1. Audit Current Topology and Scheduling Usage

Check existing node topology labels. Do not overwrite existing production
`topology.kubernetes.io/*` labels until their current use is understood.

```bash
kubectl --context "$CTX_DC1" get nodes \
  -L topology.kubernetes.io/region,topology.kubernetes.io/zone

kubectl --context "$CTX_DC2" get nodes \
  -L topology.kubernetes.io/region,topology.kubernetes.io/zone
```

Search for workloads that may depend on topology labels through scheduling,
anti-affinity, topology spread, or storage-related placement.

```bash
kubectl --context "$CTX_DC1" get deploy,statefulset,daemonset -A -o yaml > /tmp/dc1-workloads.yaml
kubectl --context "$CTX_DC2" get deploy,statefulset,daemonset -A -o yaml > /tmp/dc2-workloads.yaml

rg 'topology.kubernetes.io/(region|zone)|topologySpreadConstraints|nodeAffinity|podAntiAffinity' \
  /tmp/dc1-workloads.yaml /tmp/dc2-workloads.yaml
```

Record current pods for the API provider service.

```bash
kubectl --context "$CTX_DC1" -n "$NS" get svc "$SERVICE" -o wide
kubectl --context "$CTX_DC2" -n "$NS" get svc "$SERVICE" -o wide

kubectl --context "$CTX_DC1" -n "$NS" get endpointslice \
  -l kubernetes.io/service-name="$SERVICE" -o wide

kubectl --context "$CTX_DC2" -n "$NS" get endpointslice \
  -l kubernetes.io/service-name="$SERVICE" -o wide
```

## 2. Add Region Labels to Existing Nodes

If all nodes in each cluster belong to the same data center, label all nodes in
that cluster. Keep existing `zone` labels unchanged unless there is a separate
approved topology migration.

```bash
kubectl --context "$CTX_DC1" label nodes --all \
  topology.kubernetes.io/region=dc1 \
  --overwrite

kubectl --context "$CTX_DC2" label nodes --all \
  topology.kubernetes.io/region=dc2 \
  --overwrite
```

Verify labels.

```bash
kubectl --context "$CTX_DC1" get nodes \
  -L topology.kubernetes.io/region,topology.kubernetes.io/zone

kubectl --context "$CTX_DC2" get nodes \
  -L topology.kubernetes.io/region,topology.kubernetes.io/zone
```

## 3. Make Cross-DC Service Discovery Opt-In When Needed

Before exchanging remote secrets, configure Istio so services stay cluster-local
by default. This prevents existing internal service calls from unexpectedly
balancing across `dc1` and `dc2` as soon as multicluster discovery is enabled.
Use this safeguard when the namespace sameness audit finds matching service
names that must remain local. If the BFF/API topology has no unrelated matching
service names and BFF still uses LB DNS names, this step can be skipped for
blast-radius control.

Add this to the Istio `MeshConfig` in both clusters using the production install
method for the environment.

```yaml
meshConfig:
  serviceSettings:
  - settings:
      clusterLocal: true
    hosts:
    - "*"
```

For Helm-managed Istio, the values overlay is typically:

```yaml
meshConfig:
  serviceSettings:
  - settings:
      clusterLocal: true
    hosts:
    - "*"
```

Apply through the production Helm/GitOps workflow. For a direct Helm upgrade,
use the existing chart version and values files for the cluster.

```bash
helm --kube-context "$CTX_DC1" upgrade --install istiod istio/istiod \
  -n istio-system \
  --version <istio-version> \
  --values <dc1-istiod-values-with-clusterlocal.yaml>

helm --kube-context "$CTX_DC2" upgrade --install istiod istio/istiod \
  -n istio-system \
  --version <istio-version> \
  --values <dc2-istiod-values-with-clusterlocal.yaml>
```

Verify that the rendered mesh config contains the global `clusterLocal` rule.

```bash
kubectl --context "$CTX_DC1" -n istio-system get cm istio -o yaml | \
  yq '.data.mesh' | rg 'serviceSettings|clusterLocal'

kubectl --context "$CTX_DC2" -n istio-system get cm istio -o yaml | \
  yq '.data.mesh' | rg 'serviceSettings|clusterLocal'
```

## 4. Configure Istio Multicluster Between dc1 and dc2

Confirm both clusters use compatible Istio configuration: shared trust, same
mesh model, distinct cluster names, and network names.

```bash
kubectl --context "$CTX_DC1" -n istio-system get cm istio -o yaml
kubectl --context "$CTX_DC2" -n istio-system get cm istio -o yaml

istioctl --context "$CTX_DC1" proxy-status
istioctl --context "$CTX_DC2" proxy-status
```

Confirm or install east-west gateways and cross-network exposure according to
the production Istio installation method. Then exchange remote secrets.

```bash
istioctl create-remote-secret \
  --context "$CTX_DC2" \
  --name dc2 | kubectl --context "$CTX_DC1" apply -f -

istioctl create-remote-secret \
  --context "$CTX_DC1" \
  --name dc1 | kubectl --context "$CTX_DC2" apply -f -
```

Verify remote cluster discovery from both sides.

```bash
istioctl remote-clusters --context "$CTX_DC1"
istioctl remote-clusters --context "$CTX_DC2"
```

Verify the provider service host exists in both clusters with the same namespace
and service name.

```bash
kubectl --context "$CTX_DC1" -n "$NS" get svc "$SERVICE" -o yaml
kubectl --context "$CTX_DC2" -n "$NS" get svc "$SERVICE" -o yaml
```

## 5. Allow the Approved Provider Service to be Mesh-Wide

For each provider service approved for cross-DC failover, add a more specific
`clusterLocal: false` exception in both clusters. Keep the global `clusterLocal:
true` rule.

```yaml
meshConfig:
  serviceSettings:
  - settings:
      clusterLocal: true
    hosts:
    - "*"
  - settings:
      clusterLocal: false
    hosts:
    - "<service>.<namespace>.svc.cluster.local"
```

For Helm-managed Istio, add the service-specific exception to the same values
overlay used for `istiod`.

```bash
helm --kube-context "$CTX_DC1" upgrade --install istiod istio/istiod \
  -n istio-system \
  --version <istio-version> \
  --values <dc1-istiod-values-with-service-exception.yaml>

helm --kube-context "$CTX_DC2" upgrade --install istiod istio/istiod \
  -n istio-system \
  --version <istio-version> \
  --values <dc2-istiod-values-with-service-exception.yaml>
```

Verify the exception is present.

```bash
kubectl --context "$CTX_DC1" -n istio-system get cm istio -o yaml | \
  yq '.data.mesh' | rg "${SERVICE}\\.${NS}\\.svc\\.cluster\\.local|clusterLocal"

kubectl --context "$CTX_DC2" -n istio-system get cm istio -o yaml | \
  yq '.data.mesh' | rg "${SERVICE}\\.${NS}\\.svc\\.cluster\\.local|clusterLocal"
```

## 6. Create DestinationRule for Local-First Failover

Create one `DestinationRule` per provider service that should fail over between
data centers. Apply the same rule in both clusters so clients in either data
center receive the same policy.

```bash
cat > /tmp/"$SERVICE"-locality-failover.yaml <<EOF
apiVersion: networking.istio.io/v1
kind: DestinationRule
metadata:
  name: ${SERVICE}-locality-failover
  namespace: ${NS}
spec:
  host: ${SERVICE}.${NS}.svc.cluster.local
  trafficPolicy:
    loadBalancer:
      localityLbSetting:
        enabled: true
        failover:
        - from: dc1
          to: dc2
        - from: dc2
          to: dc1
    outlierDetection:
      consecutive5xxErrors: 1
      consecutiveGatewayErrors: 1
      interval: 1s
      baseEjectionTime: 30s
      maxEjectionPercent: 100
EOF

kubectl --context "$CTX_DC1" apply -f /tmp/"$SERVICE"-locality-failover.yaml
kubectl --context "$CTX_DC2" apply -f /tmp/"$SERVICE"-locality-failover.yaml
```

Check that the rule exists in both clusters.

```bash
kubectl --context "$CTX_DC1" -n "$NS" get destinationrule "${SERVICE}-locality-failover" -o yaml
kubectl --context "$CTX_DC2" -n "$NS" get destinationrule "${SERVICE}-locality-failover" -o yaml
```

## 7. Restart Affected Provider Workloads

Because the clusters are already running, provider pods that existed before the
node labels may still have empty Istio endpoint locality. Restart only provider
workloads covered by the new `DestinationRule`, ideally in a maintenance window
or through the normal progressive rollout process.

For Deployments:

```bash
kubectl --context "$CTX_DC1" -n "$NS" rollout restart deploy/"$PROVIDER_WORKLOAD"
kubectl --context "$CTX_DC2" -n "$NS" rollout restart deploy/"$PROVIDER_WORKLOAD"

kubectl --context "$CTX_DC1" -n "$NS" rollout status deploy/"$PROVIDER_WORKLOAD" --timeout=10m
kubectl --context "$CTX_DC2" -n "$NS" rollout status deploy/"$PROVIDER_WORKLOAD" --timeout=10m
```

For StatefulSets:

```bash
kubectl --context "$CTX_DC1" -n "$NS" rollout restart statefulset/"$PROVIDER_WORKLOAD"
kubectl --context "$CTX_DC2" -n "$NS" rollout restart statefulset/"$PROVIDER_WORKLOAD"

kubectl --context "$CTX_DC1" -n "$NS" rollout status statefulset/"$PROVIDER_WORKLOAD" --timeout=10m
kubectl --context "$CTX_DC2" -n "$NS" rollout status statefulset/"$PROVIDER_WORKLOAD" --timeout=10m
```

If client workloads were also running before topology labels were added, restart
them or force an Envoy reconnect during the same rollout window. This removes
ambiguity around source locality and stale proxy state.

```bash
kubectl --context "$CTX_DC1" -n "$NS" rollout restart deploy/"$CLIENT_WORKLOAD"
kubectl --context "$CTX_DC2" -n "$NS" rollout restart deploy/"$CLIENT_WORKLOAD"

kubectl --context "$CTX_DC1" -n "$NS" rollout status deploy/"$CLIENT_WORKLOAD" --timeout=10m
kubectl --context "$CTX_DC2" -n "$NS" rollout status deploy/"$CLIENT_WORKLOAD" --timeout=10m
```

## 8. Verify Istio Locality in the Control Plane

Check that Istiod now sees provider endpoints with `dc1//` and `dc2//`
locality. Run from either cluster context.

```bash
istioctl --context "$CTX_DC1" x internal-debug endpointShardz | \
  jq --arg host "${SERVICE}.${NS}.svc.cluster.local" \
     --arg ns "$NS" \
    '.[$host][$ns].Shards
     | to_entries[]
     | {cluster: .key, locality: [.value[].Locality.Label]}'

istioctl --context "$CTX_DC2" x internal-debug endpointShardz | \
  jq --arg host "${SERVICE}.${NS}.svc.cluster.local" \
     --arg ns "$NS" \
    '.[$host][$ns].Shards
     | to_entries[]
     | {cluster: .key, locality: [.value[].Locality.Label]}'
```

Expected localities:

```text
Kubernetes/<dc1-cluster-name> -> dc1//
Kubernetes/<dc2-cluster-name> -> dc2//
```

## 9. Verify Client Envoy Received Locality Endpoints

Pick a client pod in each data center and inspect its EDS view for the provider
service.

```bash
CLIENT_POD_DC1=$(kubectl --context "$CTX_DC1" -n "$NS" get pod \
  -l "$CLIENT_LABEL_SELECTOR" -o jsonpath='{.items[0].metadata.name}')

CLIENT_POD_DC2=$(kubectl --context "$CTX_DC2" -n "$NS" get pod \
  -l "$CLIENT_LABEL_SELECTOR" -o jsonpath='{.items[0].metadata.name}')

istioctl --context "$CTX_DC1" proxy-config endpoints "$CLIENT_POD_DC1" -n "$NS" \
  --cluster "outbound|${SERVICE_PORT}||${SERVICE}.${NS}.svc.cluster.local" -o json | \
  jq '.[] | .hostStatuses[]
      | {address: .address.socketAddress, locality: .locality, health: .healthStatus}'

istioctl --context "$CTX_DC2" proxy-config endpoints "$CLIENT_POD_DC2" -n "$NS" \
  --cluster "outbound|${SERVICE_PORT}||${SERVICE}.${NS}.svc.cluster.local" -o json | \
  jq '.[] | .hostStatuses[]
      | {address: .address.socketAddress, locality: .locality, health: .healthStatus}'
```

## 10. Verify Local-First Traffic

Send repeated requests from clients in each data center. The response or metrics
must identify the serving data center.

```bash
kubectl --context "$CTX_DC1" -n "$NS" exec "$CLIENT_POD_DC1" -c "$APP_CONTAINER" -- \
  sh -c "for i in \$(seq 1 50); do curl -s http://${SERVICE}:${SERVICE_PORT}${TEST_PATH}; done"

kubectl --context "$CTX_DC2" -n "$NS" exec "$CLIENT_POD_DC2" -c "$APP_CONTAINER" -- \
  sh -c "for i in \$(seq 1 50); do curl -s http://${SERVICE}:${SERVICE_PORT}${TEST_PATH}; done"
```

Expected result:

- traffic from dc1 serves from dc1 while dc1 endpoints are healthy;
- traffic from dc2 serves from dc2 while dc2 endpoints are healthy.

## 11. Verify Failover and Recovery

Prefer a staging service or one replica/canary instance for production testing.
If a controlled full-provider test is approved, temporarily scale the provider
in one data center to zero.

```bash
kubectl --context "$CTX_DC2" -n "$NS" scale deploy/"$PROVIDER_WORKLOAD" --replicas=0
kubectl --context "$CTX_DC2" -n "$NS" rollout status deploy/"$PROVIDER_WORKLOAD" --timeout=5m

kubectl --context "$CTX_DC2" -n "$NS" exec "$CLIENT_POD_DC2" -c "$APP_CONTAINER" -- \
  sh -c "for i in \$(seq 1 20); do curl -s http://${SERVICE}:${SERVICE_PORT}${TEST_PATH}; done"
```

Expected result: dc2 clients fail over to dc1.

Restore the provider and verify traffic returns to local dc2.

```bash
kubectl --context "$CTX_DC2" -n "$NS" scale deploy/"$PROVIDER_WORKLOAD" --replicas="$ORIGINAL_REPLICA_COUNT"
kubectl --context "$CTX_DC2" -n "$NS" rollout status deploy/"$PROVIDER_WORKLOAD" --timeout=10m

kubectl --context "$CTX_DC2" -n "$NS" exec "$CLIENT_POD_DC2" -c "$APP_CONTAINER" -- \
  sh -c "for i in \$(seq 1 20); do curl -s http://${SERVICE}:${SERVICE_PORT}${TEST_PATH}; done"
```

## 12. Rollback

Delete only the service-specific `DestinationRule` to disable locality failover
policy for that provider service.

```bash
kubectl --context "$CTX_DC1" -n "$NS" delete destinationrule "${SERVICE}-locality-failover"
kubectl --context "$CTX_DC2" -n "$NS" delete destinationrule "${SERVICE}-locality-failover"
```

Do not remove `topology.kubernetes.io/region` labels unless the scheduling and
storage impact has been reviewed. If removal is explicitly approved:

```bash
kubectl --context "$CTX_DC1" label nodes --all topology.kubernetes.io/region-
kubectl --context "$CTX_DC2" label nodes --all topology.kubernetes.io/region-
```
