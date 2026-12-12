#!/usr/bin/env bash
set -Eeuo pipefail

script_directory="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
repository_root="$(cd -- "${script_directory}/.." && pwd)"
cluster_name="flask-gitops"

for command_name in docker kind kubectl; do
  if ! command -v "${command_name}" >/dev/null 2>&1; then
    echo "Required command is missing: ${command_name}. Run ./install.sh first." >&2
    exit 1
  fi
done

if ! docker info >/dev/null 2>&1; then
  echo "Docker is not accessible. Check that the service is running and reconnect after adding your user to the docker group." >&2
  echo "Diagnostics: sudo systemctl status docker; id; docker info" >&2
  exit 1
fi

if kind get clusters | grep -Fxq "${cluster_name}"; then
  echo "KIND cluster '${cluster_name}' already exists; leaving it unchanged."
else
  kind create cluster --config "${repository_root}/kind/kind-config.yaml"
fi

kubectl config use-context "kind-${cluster_name}" >/dev/null
kubectl cluster-info --context "kind-${cluster_name}"
kubectl --context "kind-${cluster_name}" wait \
  --for=condition=Ready node --all --timeout=180s
docker port "${cluster_name}-control-plane" 30080/tcp | grep -q ':80$' || {
  echo "KIND host port 80 is not mapped to NodePort 30080." >&2
  exit 1
}
docker port "${cluster_name}-control-plane" 30443/tcp | grep -q ':443$' || {
  echo "KIND host port 443 is not mapped to NodePort 30443." >&2
  exit 1
}
echo "KIND cluster '${cluster_name}' is ready."
