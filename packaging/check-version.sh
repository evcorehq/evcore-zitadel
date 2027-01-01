#!/usr/bin/env bash
# Fails when Zitadel has a later version than the package, with the same major
# version. It needs git.
#
# usage: packaging/check-version.sh
set -euo pipefail

# shellcheck source=versions.env
source "$(dirname "${BASH_SOURCE[0]}")/../versions.env"

source_url=https://github.com/zitadel/zitadel
latest="$(git ls-remote --tags --refs "${source_url}" \
  "v${ZITADEL_VERSION%%.*}.*" \
  | sed -nE 's|.*refs/tags/v([0-9]+\.[0-9]+\.[0-9]+)$|\1|p' \
  | sort --version-sort | tail -n 1)"

if [[ "${latest}" != "${ZITADEL_VERSION}" ]]; then
  echo "Zitadel ${latest} is there. The package has ${ZITADEL_VERSION}." >&2
  echo "${source_url}/releases/tag/v${latest}" >&2
  exit 1
fi
echo "Zitadel ${ZITADEL_VERSION} is the latest version"
