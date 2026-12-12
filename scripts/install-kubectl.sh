#!/usr/bin/env bash
set -Eeuo pipefail

version="v1.37.4"
architecture="$(dpkg --print-architecture)"
case "${architecture}" in
  amd64|arm64) ;;
  *)
    echo "Unsupported CPU architecture for kubectl: ${architecture}" >&2
    exit 1
    ;;
esac

temporary_directory="$(mktemp -d)"
trap 'rm -rf "${temporary_directory}"' EXIT
cd "${temporary_directory}"

base_url="https://dl.k8s.io/release/${version}/bin/linux/${architecture}"
curl -fsSLO "${base_url}/kubectl"
curl -fsSLO "${base_url}/kubectl.sha256"
echo "$(cat kubectl.sha256)  kubectl" | sha256sum --check -
sudo install -o root -g root -m 0755 kubectl /usr/local/bin/kubectl

installed_version="$(kubectl version --client -o json | python3 -c 'import json,sys; print(json.load(sys.stdin)["clientVersion"]["gitVersion"])')"
if [[ "${installed_version}" != "${version}" ]]; then
  echo "kubectl version mismatch: expected ${version}, got ${installed_version}" >&2
  exit 1
fi
echo "Installed kubectl ${installed_version}."
