#!/usr/bin/env bash
set -Eeuo pipefail

version="v0.33.0"
architecture="$(dpkg --print-architecture)"
case "${architecture}" in
  amd64) kind_architecture="amd64" ;;
  arm64) kind_architecture="arm64" ;;
  *)
    echo "Unsupported CPU architecture for KIND: ${architecture}" >&2
    exit 1
    ;;
esac

temporary_file="$(mktemp)"
trap 'rm -f "${temporary_file}"' EXIT
curl -fsSL "https://kind.sigs.k8s.io/dl/${version}/kind-linux-${kind_architecture}" \
  -o "${temporary_file}"
sudo install -o root -g root -m 0755 "${temporary_file}" /usr/local/bin/kind

installed_version="$(kind version)"
if [[ "${installed_version}" != *"${version}"* ]]; then
  echo "KIND version mismatch: expected ${version}, got ${installed_version}" >&2
  exit 1
fi
echo "Installed ${installed_version}."
