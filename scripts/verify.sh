#!/usr/bin/env bash
set -Eeuo pipefail

script_directory="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
repository_root="$(cd -- "${script_directory}/.." && pwd)"

fail() {
  echo "VERIFY FAILED: $*" >&2
  exit 1
}

for command_name in docker kind kubectl python3 curl; do
  command -v "${command_name}" >/dev/null 2>&1 \
    || fail "Missing '${command_name}'. Follow the installation steps in README.md."
done

docker info >/dev/null 2>&1 \
  || fail "Docker daemon is unavailable or your user lacks permission. Check: sudo systemctl status docker; id; docker info"

python3 -c 'import yaml' >/dev/null 2>&1 \
  || fail "PyYAML is missing. Install it with: sudo apt-get update && sudo apt-get install -y python3-yaml"

python3 - "${repository_root}" <<'PY'
from pathlib import Path
import sys
import yaml

root = Path(sys.argv[1])
files = sorted(
    path
    for folder in ("argocd", "kind", "kubernetes")
    for path in (root / folder).rglob("*")
    if path.is_file() and path.suffix in {".yaml", ".yml"}
)
if not files:
    raise SystemExit("No YAML files found to validate")

for path in files:
    try:
        documents = list(yaml.safe_load_all(path.read_text(encoding="utf-8")))
    except yaml.YAMLError as error:
        raise SystemExit(f"Invalid YAML in {path.relative_to(root)}: {error}") from error
    if not documents or any(document is None for document in documents):
        raise SystemExit(f"Empty YAML document in {path.relative_to(root)}")

def load(relative_path):
    return yaml.safe_load((root / relative_path).read_text(encoding="utf-8"))

flask_app = load("argocd/flask-app.yaml")
root_app = load("argocd/app-of-apps.yaml")
project = load("argocd/project.yaml")

policy = flask_app["spec"]["syncPolicy"]["automated"]
if policy.get("selfHeal") is not True or policy.get("prune") is not True:
    raise SystemExit("Automated self-heal/prune missing in flask-app")
source = flask_app["spec"]["source"]
if "helm" in source or "sources" in flask_app["spec"]:
    raise SystemExit("flask-app must use plain Kubernetes YAML")
if "REPLACE_WITH_OWNER" in source["repoURL"]:
    raise SystemExit("GitHub owner placeholder remains in flask-app")
if source["path"] != "kubernetes/flask-app":
    raise SystemExit("Incorrect Flask Argo CD source path")
if not (root / source["path"]).is_dir():
    raise SystemExit(f"Argo CD source directory does not exist: {source['path']}")
if project["spec"]["destinations"] != [{
    "namespace": "flask-app",
    "server": "https://kubernetes.default.svc",
}]:
    raise SystemExit("AppProject must restrict deployment to the flask-app namespace")

if "REPLACE_WITH_OWNER" in root_app["spec"]["source"]["repoURL"]:
    raise SystemExit("GitHub owner placeholder remains in the App of Apps")
if project["spec"]["sourceRepos"] != [root_app["spec"]["source"]["repoURL"]]:
    raise SystemExit("AppProject source repository does not match the App of Apps")

kind_config = load("kind/kind-config.yaml")
mappings = {
    (item["hostPort"], item["containerPort"])
    for item in kind_config["nodes"][0]["extraPortMappings"]
}
if mappings != {(80, 30080)}:
    raise SystemExit("KIND must map EC2 HTTP port 80 to NodePort 30080 only")

flask_deployment = load("kubernetes/flask-app/deployment.yaml")
flask_service = load("kubernetes/flask-app/service.yaml")
flask_container = flask_deployment["spec"]["template"]["spec"]["containers"][0]
if flask_container["image"] != "docker.io/pramodtopzz/flask-gitops-demo:1.0.0":
    raise SystemExit("Flask image does not match the published Docker Hub image")
if flask_container["ports"][0]["containerPort"] != 5000:
    raise SystemExit("Flask container port is not 5000")
if flask_service["spec"]["selector"] != flask_deployment["spec"]["selector"]["matchLabels"]:
    raise SystemExit("Flask Service selector does not match the Deployment")
if flask_service["spec"]["type"] != "NodePort":
    raise SystemExit("Flask Service must be exposed as NodePort")
service_port = flask_service["spec"]["ports"][0]
if service_port["nodePort"] != 30080 or service_port["port"] != 80:
    raise SystemExit("Flask Service must expose NodePort 30080 on service port 80")

print(f"YAML syntax valid: {len(files)} source files")
print("Argo CD sync, Flask image/Service, and direct KIND NodePort mapping are consistent")
PY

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

wait_for_application flask-app
kubectl -n flask-app rollout status deployment/flask-app --timeout=180s \
  || fail "Flask Deployment did not become available."
kubectl -n flask-app get endpoints flask-app -o jsonpath='{.subsets[0].addresses[0].ip}' \
  | grep -q . || fail "Flask Service has no ready endpoints."
kubectl -n flask-app get service flask-app \
  -o jsonpath='{.spec.ports[?(@.name=="http")].nodePort}' \
  | grep -Fxq 30080 || fail "Flask HTTP NodePort 30080 is missing."

response="$(curl --fail --silent --show-error \
  --max-time 10 http://127.0.0.1/healthz)" \
  || fail "HTTP request through host port 80 failed. Check KIND mapping, Flask Service, and security group."
grep -q '"status":"ok"' <<<"${response}" \
  || fail "Health endpoint returned an unexpected response: ${response}"

echo "All checks passed. Health response: ${response}"
