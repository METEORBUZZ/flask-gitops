#!/usr/bin/env bash
set -Eeuo pipefail

script_directory="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
repository_root="$(cd -- "${script_directory}/.." && pwd)"
cluster_name="flask-gitops"
expected_context="kind-${cluster_name}"

for command_name in kind kubectl; do
  if ! command -v "${command_name}" >/dev/null 2>&1; then
    echo "Required command is missing: ${command_name}." >&2
    exit 1
  fi
done

if [[ "${1:-}" != "--yes" ]]; then
  echo "This removes the Argo CD-managed applications and the KIND cluster '${cluster_name}'." >&2
  read -r -p "Type '${cluster_name}' to confirm: " confirmation
  if [[ "${confirmation}" != "${cluster_name}" ]]; then
    echo "Cleanup cancelled."
    exit 0
  fi
fi

if kind get clusters 2>/dev/null | grep -Fxq "${cluster_name}"; then
  current_context="$(kubectl config current-context 2>/dev/null || true)"
  if [[ "${current_context}" != "${expected_context}" ]]; then
    echo "Refusing cleanup: kubectl context is '${current_context:-none}', expected '${expected_context}'." >&2
    echo "Run kubectl config use-context ${expected_context}, then retry." >&2
    exit 1
  fi
fi

if kubectl --context "${expected_context}" -n argocd \
  get application flask-gitops-root >/dev/null 2>&1; then
  kubectl --context "${expected_context}" delete \
    -f "${repository_root}/argocd/app-of-apps.yaml" \
    --wait=true --timeout=10m
fi

if kubectl --context "${expected_context}" get namespace argocd >/dev/null 2>&1; then
  kubectl --context "${expected_context}" delete \
    -f "${repository_root}/argocd/project.yaml" \
    --ignore-not-found=true --wait=true --timeout=2m
fi

if kind get clusters 2>/dev/null | grep -Fxq "${cluster_name}"; then
  kind delete cluster --name "${cluster_name}"
else
  echo "KIND cluster '${cluster_name}' is already absent."
fi

echo "GitOps workloads and KIND cluster removed. EC2 and GitHub/Docker Hub repositories are unchanged."
