#!/usr/bin/env bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/common.sh
source "${SCRIPT_DIR}/../lib/common.sh"

require_cmd istioctl
require_cmd kubectl

create_remote_secret() {
  local from_cluster="$1"
  local to_cluster="$2"

  log "Creating remote secret: ${from_cluster} -> ${to_cluster}"
  istioctl create-remote-secret \
    --context="kind-${from_cluster}" \
    --server="https://${from_cluster}-control-plane:6443" \
    --name="${from_cluster}" | \
    kubectl --context="kind-${to_cluster}" apply -f -
}

create_remote_secret api-dc1 bff-dc1
create_remote_secret bff-dc1 api-dc1

create_remote_secret api-dc2 bff-dc1
create_remote_secret bff-dc1 api-dc2

log "Verifying remote cluster visibility"
istioctl remote-clusters --context=kind-bff-dc1
istioctl remote-clusters --context=kind-api-dc1
istioctl remote-clusters --context=kind-api-dc2
