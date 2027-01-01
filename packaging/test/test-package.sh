#!/usr/bin/env bash
# Tests a package next to evcore on a clean host: a container with systemd. It
# needs Docker.
#
# usage: packaging/test/test-package.sh <evcore package file>
#          <evcore-zitadel package file> [base image]
set -euo pipefail

if [[ $# -lt 2 || $# -gt 3 ]]; then
  echo "usage: packaging/test/test-package.sh <evcore package file>" \
    "<evcore-zitadel package file> [base image]" >&2
  exit 2
fi

evcore="$1"
package="$2"
folder="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

case "${package}" in
  *.deb) format=deb base="${3:-debian:13}" ;;
  *.rpm) format=rpm base="${3:-rockylinux/rockylinux:9}" ;;
  *) echo "not a .deb or .rpm file: ${package}" >&2; exit 2 ;;
esac

image="evcore-zitadel-test:${format}"
docker build --tag "${image}" --build-arg "BASE=${base}" \
  --file "${folder}/${format}.Dockerfile" "${folder}"

# systemd needs a writable cgroup tree and its own /run.
container="$(docker run --detach --privileged --tmpfs /run --tmpfs /tmp \
  "${image}")"
trap 'docker rm --force "${container}" >/dev/null' EXIT

docker cp "${evcore}" "${container}:/root/evcore.${format}"
docker cp "${package}" "${container}:/root/evcore-zitadel.${format}"
docker cp "${folder}/check-install.sh" "${container}:/root/check-install.sh"

for _ in $(seq 60); do
  state="$(docker exec "${container}" systemctl is-system-running 2>/dev/null || true)"
  [[ "${state}" == running || "${state}" == degraded ]] && break
  sleep 1
done

docker exec "${container}" bash /root/check-install.sh \
  "/root/evcore.${format}" "/root/evcore-zitadel.${format}"
