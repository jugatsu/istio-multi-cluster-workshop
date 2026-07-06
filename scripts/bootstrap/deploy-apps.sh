#!/usr/bin/env bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/common.sh
source "${SCRIPT_DIR}/../lib/common.sh"

require_cmd kubectl

label_injection() {
  local context="$1"
  kubectl --context "$context" label namespace default istio-injection=enabled --overwrite
}

apply_manifest() {
  local context="$1"
  local file="$2"
  kubectl --context "$context" apply -f "${ROOT_DIR}/manifests/apps/${file}"
}

log "Enabling sidecar injection on default namespace in all clusters"
label_injection kind-bff-dc1
label_injection kind-api-dc1
label_injection kind-api-dc2

log "Deploying BFF workload to bff-dc1"
apply_manifest kind-bff-dc1 curl.yaml

log "Deploying API workload to api-dc1"
apply_manifest kind-api-dc1 helloworld-dc1.yaml

log "Deploying API workload to api-dc2"
apply_manifest kind-api-dc2 helloworld-dc2.yaml
