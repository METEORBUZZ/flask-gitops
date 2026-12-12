#!/usr/bin/env bash
set -Eeuo pipefail

script_directory="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
repository_root="$(cd -- "${script_directory}" && pwd)"

if [[ "${EUID}" -eq 0 ]]; then
  echo "Run ./install.sh as the Ubuntu login user, not with sudo." >&2
  exit 1
fi

if grep -R -n -E 'REPLACE_WITH_OWNER|REPLACE_WITH_DOCKERHUB_USERNAME' \
  "${repository_root}/argocd" "${repository_root}/helm/flask-app/values.yaml"; then
  echo "Replace the GitHub owner and Docker Hub username, commit, and push before installation." >&2
  exit 1
fi

sudo apt-get update
sudo apt-get install -y python3-yaml

"${repository_root}/scripts/install-docker.sh"
"${repository_root}/scripts/install-kubectl.sh"
"${repository_root}/scripts/install-kind.sh"
"${repository_root}/scripts/install-helm.sh"

if ! docker info >/dev/null 2>&1; then
  echo >&2
  echo "Installers are complete, but this login session has not picked up docker-group membership." >&2
  echo "Log out of SSH, reconnect, cd to this repository, then rerun ./install.sh." >&2
  exit 1
fi

"${repository_root}/scripts/create-cluster.sh"
"${repository_root}/scripts/install-argocd.sh"

echo "Bootstrap complete. Wait for the child Applications, then run ./scripts/verify.sh."
