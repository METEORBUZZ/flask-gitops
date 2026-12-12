#!/usr/bin/env bash
set -Eeuo pipefail

script_directory="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
repository_root="$(cd -- "${script_directory}/.." && pwd)"
argocd_version="v3.6.6"

expected_context="kind-flask-gitops"
current_context="$(kubectl config current-context 2>/dev/null || true)"
if [[ "${current_context}" != "${expected_context}" ]]; then
  echo "Wrong kubectl context: expected '${expected_context}', got '${current_context:-none}'." >&2
  echo "Run ./scripts/create-cluster.sh to select the KIND context." >&2
  exit 1
fi

if ! kubectl --context "${expected_context}" cluster-info >/dev/null 2>&1; then
  echo "kubectl cannot reach a Kubernetes cluster. Run ./scripts/create-cluster.sh first." >&2
  exit 1
fi

if grep -R -n -E 'REPLACE_WITH_OWNER|REPLACE_WITH_DOCKERHUB_USERNAME' \
  "${repository_root}/argocd" \
  "${repository_root}/helm/flask-app/values.yaml"; then
  echo "Replace GitHub and Docker Hub placeholders, commit, and push before bootstrapping Argo CD." >&2
  exit 1
fi

kubectl --context "${expected_context}" get namespace argocd >/dev/null 2>&1 \
  || kubectl --context "${expected_context}" create namespace argocd
kubectl --context "${expected_context}" apply -n argocd \
  -f "https://raw.githubusercontent.com/argoproj/argo-cd/${argocd_version}/manifests/install.yaml"
kubectl --context "${expected_context}" -n argocd wait \
  --for=condition=Available deployment \
  --all --timeout=10m

kubectl --context "${expected_context}" apply -f "${repository_root}/argocd/project.yaml"
kubectl --context "${expected_context}" apply -f "${repository_root}/argocd/app-of-apps.yaml"

echo "Argo CD ${argocd_version} is ready and the root GitOps Application is installed."
echo "Check child applications with: kubectl -n argocd get applications"
