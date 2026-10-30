#!/usr/bin/env bash
#
# run.sh — builds the moq-media-builds image and runs a build on this host,
# leaving the binaries in ./out/<timestamp>/. Needs Docker; nothing else.
#
#   ./run.sh [--dev] COMPONENT...      COMPONENT: ffmpeg, obs (x264 always)
#
#   GITHUB_TOKEN=… ./run.sh ffmpeg              # clean, from-scratch build
#   GITHUB_TOKEN=… ./run.sh ffmpeg obs          # both, on this host
#   GITHUB_TOKEN=… ./run.sh --dev obs           # incremental build (debugging)
#   GITHUB_TOKEN=… FFMPEG_REF=my-branch ./run.sh ffmpeg
#   GITHUB_TOKEN=… MOQ_CONGESTION_CONTROL=cubic ./run.sh ffmpeg obs   # CC sweep
#   GITHUB_TOKEN=… S3_URI=s3://bucket/moq-media-builds ./run.sh obs   # also uploads
#
# The *_REPO / *_REF variables documented in scripts/build-all.sh are passed
# through to the container. With S3_URI set, the output directory is copied there with the
# AWS CLI (credentials from the host, e.g. an EC2 instance role).
#
# --dev keeps a named container (moq-media-dev) alive between runs, with the
# sources and build trees in a Docker volume (moq-media-work) and ./scripts
# mounted from the host: only what changed is rebuilt, packages installed by
# OBS's scripts stay installed, and script edits apply without rebuilding the
# image. The trees live in a volume, not a host directory, because git on a
# macOS bind mount fails on the OBS checkout. The container is recreated when
# the image changes; `docker rm -f moq-media-dev; docker volume rm
# moq-media-work` starts over.

set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
IMAGE="${IMAGE:-moq-media-builder}"
DEV_CONTAINER="moq-media-dev"
RUN_ID="${RUN_ID:-$(date -u +%Y%m%d-%H%M%S)}"
OUT="${ROOT}/out/${RUN_ID}"

USAGE="usage: run.sh [--dev] ffmpeg|obs [ffmpeg|obs]"
DEV=0
[[ "${1:-}" == "--dev" ]] && { DEV=1; shift; }
(( $# > 0 )) || { echo "${USAGE}" >&2; exit 1; }
for component in "$@"; do
  [[ "${component}" == ffmpeg || "${component}" == obs ]] || { echo "${USAGE}" >&2; exit 1; }
done
export COMPONENTS="$*"

: "${GITHUB_TOKEN:?set GITHUB_TOKEN to a token that can read qualabs/moq-x264 and qualabs/moq-mpeg}"

PASSTHROUGH=(GITHUB_TOKEN COMPONENTS
             X264_REPO X264_REF FFMPEG_REPO FFMPEG_REF OBS_REPO OBS_REF OBS_TAGS_REPO
             PLUGIN_REPO PLUGIN_REF MOQ5_REPO MOQ5_REF
             LIBDATACHANNEL_REPO LIBDATACHANNEL_REF
             MOQ_CONGESTION_CONTROL)
ENV_ARGS=()
for name in "${PASSTHROUGH[@]}"; do
  [[ -n "${!name:-}" ]] && ENV_ARGS+=(-e "${name}")
done

docker build --platform linux/amd64 -t "${IMAGE}" "${ROOT}"
mkdir -p "${OUT}"

if (( DEV )); then
  image_id="$(docker image inspect --format '{{.Id}}' "${IMAGE}")"
  container_image="$(docker inspect --format '{{.Image}}' "${DEV_CONTAINER}" 2>/dev/null || true)"
  if [[ "${container_image}" != "${image_id}" ]]; then
    docker rm -f "${DEV_CONTAINER}" >/dev/null 2>&1 || true
    docker run -d --platform linux/amd64 --name "${DEV_CONTAINER}" --entrypoint sleep \
      -v moq-media-work:/work \
      -v "${ROOT}/scripts:/opt/moq-media-builds/scripts:ro" \
      -v "${ROOT}/out:/outs" \
      "${IMAGE}" infinity >/dev/null
  fi
  docker start "${DEV_CONTAINER}" >/dev/null
  docker exec "${ENV_ARGS[@]}" -e "OUT=/outs/${RUN_ID}" "${DEV_CONTAINER}" \
    /opt/moq-media-builds/scripts/build-all.sh
else
  docker run --rm --platform linux/amd64 "${ENV_ARGS[@]}" -v "${OUT}:/out" "${IMAGE}"
fi

if [[ -n "${S3_URI:-}" ]]; then
  aws s3 cp --recursive "${OUT}" "${S3_URI%/}/${RUN_ID}/"
  echo "uploaded to ${S3_URI%/}/${RUN_ID}/"
fi
echo "binaries in ${OUT}"
