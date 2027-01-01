#!/usr/bin/env bash
# Builds the packages in dist/, for amd64 and arm64. It needs curl and nfpm.
#
# usage: ./build.sh
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")"
set -a
# shellcheck source=versions.env
source versions.env
set +a

rm -rf build dist
mkdir -p build dist
source_url="https://github.com/zitadel/zitadel"

for ARCH in amd64 arm64; do
  export ARCH
  checksum="SHA256_${ARCH^^}"
  archive="build/zitadel-linux-${ARCH}.tar.gz"
  curl --silent --show-error --fail --location --retry 3 --output "${archive}" \
    "${source_url}/releases/download/v${ZITADEL_VERSION}/zitadel-linux-${ARCH}.tar.gz"
  sha256sum --check --quiet <<<"${!checksum}  ${archive}"

  folder="build/${ARCH}"
  mkdir "${folder}"
  tar -xzf "${archive}" -C "${folder}" --strip-components 1 \
    "zitadel-linux-${ARCH}/zitadel" "zitadel-linux-${ARCH}/LICENSE"
  {
    echo "/usr/lib/evcore/zitadel is Zitadel ${ZITADEL_VERSION}, without changes."
    echo "Its source: ${source_url}/tree/v${ZITADEL_VERSION}"
    echo "Its licence is the second one below. The other files are of EVCore:"
    echo
    cat LICENSE
    echo
    cat "${folder}/LICENSE"
  } >"${folder}/copyright"

  for format in deb rpm; do
    nfpm package --config nfpm.yaml --packager "${format}" --target dist/
  done
done

(cd dist && sha256sum -- * >checksums.txt)
