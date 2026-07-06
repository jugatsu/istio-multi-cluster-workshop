# Istio Multicluster Kind Lab

Local lab to bootstrap a BFF/API Istio multicluster environment on Kind, including:

- per-cluster CA certs
- Istio control plane + east-west gateway on each cluster
- MetalLB for `LoadBalancer` services
- sample apps for cross-cluster traffic testing

## Prerequisites

Install these CLIs before running bootstrap:

Using [mise](https://mise.jdx.dev/) is recommended to install the required toolchain before bootstrap:

```bash
mise install
```

- `kind`
- `kubectl`
- `helm`
- `istioctl`
- `task` (go-task)
- `make`
- `openssl`
- `curl`

## Quick Start

From the repo root:

```bash
task bootstrap
```

This runs:

1. tool checks (`task doctor`)
2. Kind cluster creation (`bff-dc1`, `api-dc1`, `api-dc2`)
3. CA generation under `certs/`
4. Istio Helm repo setup
5. per-cluster bootstrap (CNI, Istio, MetalLB, east-west gateway)
6. multicluster linking (remote secrets)
7. sample app deployment
8. basic verification

## Common Commands

```bash
# Full environment bootstrap
task bootstrap

# Bootstrap without sample apps
task bootstrap SKIP_APPS=1

# Use Cilium instead of default Calico
task bootstrap CNI=cilium

# Install canary control plane on bff-dc1 (default)
task canary

# Install canary control plane with another revision name
task canary CLUSTER=bff-dc1 CANARY=canary2

# Verify cluster and remote-cluster status
task verify

# Tear down clusters
task down

# Tear down clusters + generated certs
task reset
```

## Key Versions

Defined in `Taskfile.yaml`:

- Kubernetes (Kind node image): `v1.30.10`
- Istio stable: `1.28.4`
- Istio canary: `1.29.0`

## Repo Layout

- `Taskfile.yaml`: main workflow and task orchestration
- `kind/`: Kind cluster configs
- `scripts/bootstrap/`: cluster bootstrap, mesh linking, app deployment
- `scripts/certs/`: CA/cert generation scripts
- `manifests/`: Istio, MetalLB, and sample app manifests
- `helm-values/`: cluster-specific Helm values
- `certs/`: generated cert artifacts

## Basic Verification

After bootstrap:

```bash
kubectl --context kind-bff-dc1 get pods -A
kubectl --context kind-api-dc1 get pods -A
kubectl --context kind-api-dc2 get pods -A
istioctl remote-clusters --context=kind-bff-dc1
istioctl remote-clusters --context=kind-api-dc1
istioctl remote-clusters --context=kind-api-dc2
```

## Notes

- `task certs:clean` removes generated cert outputs in `certs/bff-dc1`, `certs/api-dc1`, `certs/api-dc2`, and root cert/key artifacts.
- The bootstrap flow is intended for local experimentation and is not production-hardened.
