#!/usr/bin/env bash
set -Eeuo pipefail

version="v3.19.0"
architecture="$(dpkg --print-architecture)"
case "${architecture}" in
  amd64) archive_architecture="amd64" ;;
  arm64) archive_architecture="arm64" ;;
  *)
    echo "Unsupported CPU architecture for Helm: ${architecture}" >&2
    exit 1
    ;;
esac

temporary_directory="$(mktemp -d)"
trap 'rm -rf "${temporary_directory}"' EXIT
cd "${temporary_directory}"

archive="helm-${version}-linux-${archive_architecture}.tar.gz"
curl -fsSLO "https://get.helm.sh/${archive}"
if [[ "${archive_architecture}" == "amd64" ]]; then
  expected_sha256="a7f81ce08007091b86d8bd696eb4d86b8d0f2e1b9f6c714be62f82f96a594496"
  echo "${expected_sha256}  ${archive}" | sha256sum --check -
else
  curl -fsSLO "https://get.helm.sh/${archive}.sha256sum"
  sha256sum --check "${archive}.sha256sum"
fi
tar -xzf "${archive}"
sudo install -o root -g root -m 0755 "linux-${archive_architecture}/helm" /usr/local/bin/helm

installed_version="$(helm version --short)"
if [[ "${installed_version}" != "${version}"* ]]; then
  echo "Helm version mismatch: expected ${version}, got ${installed_version}" >&2
  exit 1
fi

helm repo add --force-update nginx-stable https://helm.nginx.com/stable
helm repo update nginx-stable
helm show chart nginx-stable/nginx-ingress --version 2.9.2 >/dev/null
echo "Installed Helm ${installed_version}; verified NGINX chart 2.9.2."
