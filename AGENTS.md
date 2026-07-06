# Repository Guidelines

## Project Structure & Module Organization
This repository is a local Istio multicluster lab for Kind.

- `Taskfile.yaml`: primary orchestration entry point.
- `kind/`: Kind cluster definitions (`bff-dc1.yaml`, `api-dc1.yaml`, `api-dc2.yaml`).
- `scripts/bootstrap/`: cluster bootstrap, mesh linking, and app deployment scripts.
- `scripts/certs/`: certificate generation helpers.
- `scripts/lib/`: shared shell utilities (logging, validation, rollout waits).
- `manifests/`: Kubernetes manifests for Istio, MetalLB, and sample apps.
- `helm-values/`: cluster-specific Helm values.
- `certs/`: generated cert artifacts (local output; do not hand-edit).

## Locality-Aware Routing Notes
The lab models two data centers as Kubernetes regions:

- `bff-dc1` nodes use `topology.kubernetes.io/region=dc1`.
- `api-dc1` nodes use `topology.kubernetes.io/region=dc1`.
- `api-dc2` nodes use `topology.kubernetes.io/region=dc2`.

The default app deployment is role-based:

- `bff-dc1` gets only `curl`.
- `api-dc1` gets only `helloworld` with `SERVICE_VERSION=dc1`.
- `api-dc2` gets only `helloworld` with `SERVICE_VERSION=dc2`.

`manifests/apps/helloworld-locality-failover.yaml` is an opt-in `DestinationRule`
for local-first `helloworld` traffic with failover between `dc1` and `dc2`.
Do not add it to the default app deployment flow unless explicitly requested.

If node topology labels are changed on existing clusters, restart affected
workload pods so Istio recomputes endpoint locality. Verify locality from the
control plane with `istioctl x internal-debug endpointShardz` and from a client
proxy with `istioctl proxy-config endpoints`.

## Build, Test, and Development Commands
Run from repo root:

- `mise install`: install pinned CLI toolchain from `.mise.toml`.
- `task doctor`: verify required tools are installed.
- `task bootstrap`: full BFF/API three-cluster environment setup.
- `task bootstrap SKIP_APPS=1`: bootstrap without sample apps.
- `task verify`: post-bootstrap validation (`kubectl get pods`, `istioctl remote-clusters`).
- `task down`: delete all Kind clusters.
- `task reset`: delete clusters and generated certs.

## Coding Style & Naming Conventions
Primary language is Bash plus YAML manifests.

- Bash scripts should use `#!/usr/bin/env bash` and `set -euo pipefail`.
- Prefer shared helpers in `scripts/lib/common.sh` (`log`, `die`, `require_cmd`).
- Use lowercase, dash-separated file names (for example, `deploy-apps.sh`, `api-dc1-lb.yaml`).
- Keep cluster naming consistent: `bff-dc1`, `api-dc1`, `api-dc2`, contexts `kind-bff-dc1`, `kind-api-dc1`, `kind-api-dc2`.

## Testing Guidelines
There is no unit-test suite in this lab; validation is integration-focused.

- Use `task verify` after infrastructure changes.
- For script changes, run `task doctor` and execute affected tasks end-to-end.
- Prefer safe dry-runs where applicable (for example, `kubectl ... --dry-run=client`).

## Commit & Pull Request Guidelines
Git history uses Conventional Commits (`chore: ...`).

- Format commits as `type(scope): summary` or `type: summary`.
- Common types: `feat`, `fix`, `chore`, `docs`.
- Keep commits focused to one logical change.
- PRs should include: purpose, key changes, validation commands run, and any manifest/value files touched.
- Include command output snippets when changing bootstrap or multicluster behavior.
