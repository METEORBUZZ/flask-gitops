#!/usr/bin/env bash
set -Eeuo pipefail

script_directory="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
repository_root="$(cd -- "${script_directory}/.." && pwd)"
temporary_directory="$(mktemp -d)"
trap 'rm -rf "${temporary_directory}"' EXIT

fail() {
  echo "VERIFY FAILED: $*" >&2
  exit 1
}

for command_name in docker kind kubectl helm python3 curl; do
  command -v "${command_name}" >/dev/null 2>&1 \
    || fail "Missing '${command_name}'. Follow the installation steps in README.md."
done

docker info >/dev/null 2>&1 \
  || fail "Docker daemon is unavailable or your user lacks permission. Try: sudo systemctl status docker; id; docker info"

python3 -c 'import yaml' >/dev/null 2>&1 \
  || fail "PyYAML is missing. Install it with: sudo apt-get update && sudo apt-get install -y python3-yaml"

if grep -R -n -E 'REPLACE_WITH_OWNER|REPLACE_WITH_DOCKERHUB_USERNAME' \
  "${repository_root}/argocd" "${repository_root}/helm"; then
  fail "Repository placeholders remain. Set the GitHub owner and Docker Hub image in argocd/ and helm/flask-app/values.yaml."
fi

python3 - "${repository_root}" <<'PY'
from pathlib import Path
import sys
import yaml

root = Path(sys.argv[1])
files = []
for directory in ("argocd", "kind", "helm"):
    files.extend((root / directory).rglob("*.yaml"))
    files.extend((root / directory).rglob("*.yml"))
files = [path for path in files if "templates" not in path.parts]
if not files:
    raise SystemExit("No YAML files found to validate")

for path in sorted(files):
    try:
        list(yaml.safe_load_all(path.read_text(encoding="utf-8")))
    except yaml.YAMLError as error:
        raise SystemExit(f"Invalid YAML in {path.relative_to(root)}: {error}") from error
print(f"YAML syntax valid: {len(files)} source files")

def load(relative_path):
    return yaml.safe_load((root / relative_path).read_text(encoding="utf-8"))

flask_app = load("argocd/flask-app.yaml")
nginx_app = load("argocd/nginx-ingress.yaml")
project = load("argocd/project.yaml")
apps = (flask_app, nginx_app)
for app in apps:
    policy = app["spec"]["syncPolicy"]["automated"]
    if not policy.get("selfHeal") or not policy.get("prune"):
        raise SystemExit(f"Automated self-heal/prune missing in {app['metadata']['name']}")

if flask_app["spec"]["source"]["path"] != "helm/flask-app":
    raise SystemExit("Flask Argo CD source must point to helm/flask-app")
nginx_sources = nginx_app["spec"]["sources"]
if (nginx_sources[0].get("chart") != "nginx-ingress"
        or nginx_sources[0].get("targetRevision") != "2.9.2"
        or "$values/helm/nginx-ingress/values.yaml"
        not in nginx_sources[0]["helm"]["valueFiles"]
        or nginx_sources[1].get("ref") != "values"):
    raise SystemExit("NGINX Argo CD chart version or Git values source is incorrect")
if "https://helm.nginx.com/stable" not in project["spec"]["sourceRepos"]:
    raise SystemExit("AppProject does not allow the official NGINX Helm repository")

kind_config = load("kind/kind-config.yaml")
mappings = {
    (item["hostPort"], item["containerPort"])
    for item in kind_config["nodes"][0]["extraPortMappings"]
}
if (80, 30080) not in mappings or (443, 30443) not in mappings:
    raise SystemExit("KIND HTTP/HTTPS host-to-NodePort mappings are incorrect")
print("Argo CD chart sources, sync policies, and KIND mappings are consistent")
PY

helm lint "${repository_root}/helm/flask-app" \
  || fail "Flask Helm chart lint failed."
helm template flask-app "${repository_root}/helm/flask-app" \
  --namespace flask-app >"${temporary_directory}/flask-app.yaml" \
  || fail "Flask Helm chart failed to render."

helm repo add --force-update nginx-stable https://helm.nginx.com/stable >/dev/null \
  || fail "Could not register the official F5 NGINX Helm repository."
helm repo update nginx-stable >/dev/null \
  || fail "Could not refresh the official F5 NGINX Helm repository index."
helm pull nginx-stable/nginx-ingress --version 2.9.2 \
  --untar --untardir "${temporary_directory}" \
  || fail "Could not download pinned NGINX chart 2.9.2."
helm lint "${temporary_directory}/nginx-ingress" \
  -f "${repository_root}/helm/nginx-ingress/values.yaml" \
  || fail "Pinned NGINX chart lint failed."
helm template nginx-ingress nginx-stable/nginx-ingress \
  --version 2.9.2 --namespace ingress-nginx \
  -f "${repository_root}/helm/nginx-ingress/values.yaml" \
  >"${temporary_directory}/nginx-ingress.yaml" \
  || fail "Pinned NGINX chart failed to render."

python3 - "${temporary_directory}" <<'PY'
from pathlib import Path
import sys
import yaml

directory = Path(sys.argv[1])
for filename in ("flask-app.yaml", "nginx-ingress.yaml"):
    try:
        documents = list(yaml.safe_load_all((directory / filename).read_text()))
    except yaml.YAMLError as error:
        raise SystemExit(f"Rendered YAML is invalid in {filename}: {error}") from error
    if not documents:
        raise SystemExit(f"No Kubernetes resources rendered in {filename}")
    print(f"Rendered YAML valid: {filename} ({len(documents)} resources)")
PY

grep -q 'nodePort: 30080' "${temporary_directory}/nginx-ingress.yaml" \
  || fail "NGINX HTTP NodePort 30080 is missing."
grep -q 'image: nginx/nginx-ingress:5.8.2' "${temporary_directory}/nginx-ingress.yaml" \
  || fail "NGINX controller image does not match the pinned 5.8.2 chart."

kind get clusters | grep -Fxq flask-gitops \
  || fail "KIND cluster flask-gitops is not running. Run ./scripts/create-cluster.sh."
kubectl config use-context kind-flask-gitops >/dev/null \
  || fail "Could not select the KIND context."
kubectl wait --for=condition=Ready node --all --timeout=120s \
  || fail "Kubernetes node is not Ready."
docker port flask-gitops-control-plane 30080/tcp | grep -q ':80$' \
  || fail "KIND host port 80 is not mapped to NodePort 30080."
kubectl get namespace argocd >/dev/null 2>&1 \
  || fail "Argo CD namespace is missing. Run ./scripts/install-argocd.sh."

wait_for_application() {
  local application="$1"
  local sync_status=""
  local health_status=""
  local attempt

  for attempt in $(seq 1 36); do
    sync_status="$(kubectl -n argocd get application "${application}" \
      -o jsonpath='{.status.sync.status}' 2>/dev/null || true)"
    health_status="$(kubectl -n argocd get application "${application}" \
      -o jsonpath='{.status.health.status}' 2>/dev/null || true)"
    if [[ "${sync_status}" == "Synced" && "${health_status}" == "Healthy" ]]; then
      echo "Argo CD ${application}: ${sync_status}/${health_status}"
      return 0
    fi
    sleep 10
  done

  kubectl -n argocd describe application "${application}" >&2 || true
  fail "Argo CD application '${application}' did not become Synced/Healthy (got ${sync_status}/${health_status})."
}

wait_for_application nginx-ingress
wait_for_application flask-app
kubectl -n flask-app rollout status deployment/flask-app --timeout=180s \
  || fail "Flask Deployment did not become available."
kubectl -n flask-app get service flask-app >/dev/null \
  || fail "Flask Service was not created."
kubectl -n flask-app get ingress flask-app >/dev/null \
  || fail "Flask Ingress was not created."

response="$(curl --fail --silent --show-error \
  --max-time 10 -H 'Host: flask.local' http://127.0.0.1/)" \
  || fail "HTTP request through EC2 host port 80 failed. Check KIND mapping, NGINX Service, Ingress, and security group."
grep -q '"application":"flask-gitops-demo"' <<<"${response}" \
  || fail "HTTP endpoint responded, but body was unexpected: ${response}"

echo "All checks passed. Application response: ${response}"
