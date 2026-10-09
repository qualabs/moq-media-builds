#!/usr/bin/env bash
#
# test.sh OUT_DIR — checks a build output directory in a clean Ubuntu 26.04
# container, as the benchmark VM would use it (see scripts/test-artifacts.sh).
#
#   ./test.sh out/20261005-181351

set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
ARTIFACTS="$(cd "${1:?usage: test.sh OUT_DIR}" && pwd)"

docker run --rm --platform linux/amd64 \
  -v "${ARTIFACTS}:/artifacts:ro" \
  -v "${ROOT}/scripts:/opt/moq-media-builds/scripts:ro" \
  -v "${ROOT}/test:/opt/moq-media-builds/test:ro" \
  ubuntu:26.04 /opt/moq-media-builds/scripts/test-artifacts.sh
