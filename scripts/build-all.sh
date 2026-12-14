#!/usr/bin/env bash
#
# build-all.sh — container entrypoint: fetches the sources at the requested
# refs, builds moq-x264, then FFmpeg and/or OBS + obs-moq against it, and leaves
# the results in /out together with BUILDINFO.md.
#
# Environment (defaults in parentheses):
#   GITHUB_TOKEN     optional: only needed to build from a private fork; every
#                    default repository is public. Never written to disk or logs
#   COMPONENTS       required: "ffmpeg", "obs" or "ffmpeg obs"; x264 is
#                    always built
#   X264_REPO/REF    qualabs/moq-x264 (648699ee)
#   FFMPEG_REPO/REF  openmoq/FFmpeg (b30809d1)
#   OBS_REPO/REF     openmoq/obs-studio (d07a5781)
#   OBS_TAGS_REPO    where OBS release tags come from (obsproject/obs-studio):
#                    OBS derives its version from git describe and the fork
#                    carries no tags
#   PLUGIN_REPO/REF  openmoq/openmoq-plugin (f9f42fc1)
#   LIBDATACHANNEL_REPO/REF
#                    paullouisageneau/libdatachannel (v0.24.6); OBS's WHIP
#                    output needs it and Ubuntu does not package it
#   MOQ5_REPO/REF    qualabs/moq5 (c55be9bc, tag mhv27-paper-libmoq)
#   MOQ_CONGESTION_CONTROL
#                    congestion control compiled into libmoq, and so into both
#                    FFmpeg and obs-moq (bbr); also bbr1, newreno, cubic,
#                    dcubic, prague, fastcc, c4
#   OUT              output directory (/out)
#
# REF can be a branch, tag, commit SHA or a ref such as refs/pull/N/merge. The
# defaults pin the commits of the MHV'27 paper builds, so an unset REF builds
# the same sources every time. openmoq/FFmpeg b30809d1 has the same source tree
# (c6597bc0) as qualabs/moq-mpeg 3bca28af, the commit the paper builds record.
#
# Builds are incremental when /work persists between runs (run.sh --dev):
# checkouts are updated in place, x264 and libmoq are skipped while their commit
# and build script are unchanged, and FFmpeg/OBS rebuild only what changed.

set -euo pipefail

SCRIPTS="$(cd "$(dirname "$0")" && pwd)"
SRC="${SRC_DIR:-/work/src}"
OUT="${OUT:-/out}"
X264_REPO="${X264_REPO:-qualabs/moq-x264}"
X264_REF="${X264_REF:-648699ee2cd3fa57b4387aee9adaf6660cbc7fa1}"
FFMPEG_REPO="${FFMPEG_REPO:-openmoq/FFmpeg}"
FFMPEG_REF="${FFMPEG_REF:-b30809d120253c004eda83ed4a6df18bfa34394d}"
OBS_REPO="${OBS_REPO:-openmoq/obs-studio}"
OBS_REF="${OBS_REF:-d07a5781a7b9fbf5e3b08cfbdc31ff3344db6fc6}"
OBS_TAGS_REPO="${OBS_TAGS_REPO:-obsproject/obs-studio}"
PLUGIN_REPO="${PLUGIN_REPO:-openmoq/openmoq-plugin}"
PLUGIN_REF="${PLUGIN_REF:-f9f42fc19faff1389dc67e4de52df3bfe748d8b4}"
LIBDATACHANNEL_REPO="${LIBDATACHANNEL_REPO:-paullouisageneau/libdatachannel}"
LIBDATACHANNEL_REF="${LIBDATACHANNEL_REF:-v0.24.6}"
MOQ5_REPO="${MOQ5_REPO:-qualabs/moq5}"
MOQ5_REF="${MOQ5_REF:-c55be9bc681cc356c748d9b95884e56beca82d98}"

log() { printf '\n=== %s\n' "$*"; }

wants() {
  [[ " ${COMPONENTS} " == *" $1 "* ]]
}

[[ -n "${COMPONENTS:-}" ]] || { echo "set COMPONENTS to ffmpeg, obs or both" >&2; exit 1; }
for component in ${COMPONENTS}; do
  [[ "${component}" == ffmpeg || "${component}" == obs ]] \
    || { echo "unknown component: ${component} (expected ffmpeg or obs)" >&2; exit 1; }
done

git_auth() {
  if [[ -n "${GITHUB_TOKEN:-}" ]]; then
    local basic
    basic="$(printf 'x-access-token:%s' "${GITHUB_TOKEN}" | base64 -w0)"
    git -c "http.https://github.com/.extraheader=AUTHORIZATION: basic ${basic}" "$@"
  else
    git "$@"
  fi
}

# fetch REPO REF DIR [full] — "full" keeps history and tags (OBS derives its
# version from git describe) and pulls submodules.
fetch() {
  local repo="$1" ref="$2" dir="$3" mode="${4:-shallow}"
  local -a depth=(--depth 1)
  [[ "${mode}" == full ]] && depth=(--tags)

  if [[ ! -d "${dir}/.git" ]]; then
    git init -q "${dir}"
    git -C "${dir}" remote add origin "https://github.com/${repo}.git"
  fi
  # A persisted checkout (--dev) may come from another repo, e.g. a fork.
  git -C "${dir}" remote set-url origin "https://github.com/${repo}.git"
  git_auth -C "${dir}" fetch -q "${depth[@]}" origin "${ref}"
  git -C "${dir}" checkout -q --force --detach FETCH_HEAD
  if [[ "${mode}" == full ]]; then
    git_auth -C "${dir}" submodule update -q --init --recursive
  fi
  echo "${repo} ${ref} -> $(git -C "${dir}" rev-parse HEAD)"
}

sha8() {
  git -C "$1" rev-parse --short=8 HEAD
}

# stamp_of SRC SCRIPT — identifies a build by the source commit and the script
# that built it; an unchanged stamp means the previous output can be reused.
stamp_of() {
  echo "$(git -C "$1" rev-parse HEAD) $(sha1sum "$2" | cut -c1-12)"
}

mkdir -p "${SRC}" "${OUT}"

log "x264"
fetch "${X264_REPO}" "${X264_REF}" "${SRC}/x264"
X264_PREFIX="${SRC}/x264-install"
X264_STAMP="$(stamp_of "${SRC}/x264" "${SCRIPTS}/build-x264.sh")"
if [[ "$(cat "${X264_PREFIX}/.stamp" 2>/dev/null)" == "${X264_STAMP}" ]]; then
  echo "x264 up to date"
else
  rm -rf "${X264_PREFIX}"
  "${SCRIPTS}/build-x264.sh" "${SRC}/x264" "${X264_PREFIX}"
  echo "${X264_STAMP}" > "${X264_PREFIX}/.stamp"
fi
X264_ID="x264-$(sha8 "${SRC}/x264")"
tar -czf "${OUT}/${X264_ID}-linux-x86_64.tar.gz" -C "${X264_PREFIX}" include lib bin

if wants ffmpeg || wants obs; then
  log "libmoq"
  fetch "${MOQ5_REPO}" "${MOQ5_REF}" "${SRC}/moq5"
  # The congestion control is compiled into libmoq, so it belongs in the stamp:
  # without it a sweep that only changes MOQ_CONGESTION_CONTROL would be told
  # "libmoq up to date" and measure the previous algorithm again.
  LIBMOQ_STAMP="$(stamp_of "${SRC}/moq5" "${SCRIPTS}/build-libmoq.sh") cc-${MOQ_CONGESTION_CONTROL:-bbr}"
  if [[ "$(cat "${SRC}/libmoq/.stamp" 2>/dev/null)" == "${LIBMOQ_STAMP}" ]]; then
    echo "libmoq up to date"
  else
    rm -rf "${SRC}/libmoq" "${SRC}/libmoq-deps"
    "${SCRIPTS}/build-libmoq.sh" "${SRC}/moq5" "${SRC}/libmoq" "${SRC}/libmoq-deps"
    echo "${LIBMOQ_STAMP}" > "${SRC}/libmoq/.stamp"
  fi
  export LIBMOQ_PREFIX="${SRC}/libmoq"
  export MOQ_PICOQUIC_SOURCE_DIR="${SRC}/libmoq-deps/picoquic/picoquic"
  export MOQ_PICOTLS_PREFIX="${SRC}/libmoq-deps/picoquic/picotls/build"
fi

if wants ffmpeg; then
  log "ffmpeg"
  fetch "${FFMPEG_REPO}" "${FFMPEG_REF}" "${SRC}/ffmpeg"
  "${SCRIPTS}/build-ffmpeg.sh" "${SRC}/ffmpeg" "${X264_PREFIX}" "${LIBMOQ_PREFIX}"
  FFMPEG_ID="ffmpeg-$(sha8 "${SRC}/ffmpeg")-${X264_ID}"
  mkdir -p "${SRC}/${FFMPEG_ID}"
  cp "${SRC}/ffmpeg/ffmpeg" "${SRC}/ffmpeg/ffprobe" "${SRC}/ffmpeg/COPYING.GPLv3" "${SRC}/${FFMPEG_ID}/"
  tar -czf "${OUT}/${FFMPEG_ID}-linux-x86_64.tar.gz" -C "${SRC}" "${FFMPEG_ID}"
fi

if wants obs; then
  log "libdatachannel"
  # full: the deps (libjuice, usrsctp, libsrtp, plog) are git submodules.
  fetch "${LIBDATACHANNEL_REPO}" "${LIBDATACHANNEL_REF}" "${SRC}/libdatachannel" full
  LIBDATACHANNEL_PREFIX="${SRC}/libdatachannel-install"
  LIBDATACHANNEL_STAMP="$(stamp_of "${SRC}/libdatachannel" "${SCRIPTS}/build-libdatachannel.sh")"
  if [[ "$(cat "${LIBDATACHANNEL_PREFIX}/.stamp" 2>/dev/null)" == "${LIBDATACHANNEL_STAMP}" ]]; then
    echo "libdatachannel up to date"
  else
    rm -rf "${LIBDATACHANNEL_PREFIX}"
    "${SCRIPTS}/build-libdatachannel.sh" "${SRC}/libdatachannel" "${LIBDATACHANNEL_PREFIX}"
    echo "${LIBDATACHANNEL_STAMP}" > "${LIBDATACHANNEL_PREFIX}/.stamp"
  fi
  export LIBDATACHANNEL_PREFIX

  log "OBS + obs-moq"
  fetch "${OBS_REPO}" "${OBS_REF}" "${SRC}/obs-studio" full
  git -C "${SRC}/obs-studio" fetch -q "https://github.com/${OBS_TAGS_REPO}.git" 'refs/tags/*:refs/tags/*'
  echo "OBS version: $(git -C "${SRC}/obs-studio" describe --tags)"
  fetch "${PLUGIN_REPO}" "${PLUGIN_REF}" "${SRC}/obs-moq" full
  "${SCRIPTS}/build-obs.sh" "${SRC}/obs-studio" "${SRC}/obs-moq" "${X264_PREFIX}" "${LIBMOQ_PREFIX}" "${OUT}"
fi

{
  echo "# moq-media-builds"
  echo
  echo "Built $(date -u +%Y-%m-%dT%H:%M:%SZ) on $(lsb_release -ds) x86_64."
  echo
  echo "| Component | Repository | Ref | Commit |"
  echo "|---|---|---|---|"
  echo "| x264 | ${X264_REPO} | ${X264_REF} | $(git -C "${SRC}/x264" rev-parse HEAD) |"
  if wants ffmpeg || wants obs; then
    echo "| libmoq | ${MOQ5_REPO} | ${MOQ5_REF} | $(git -C "${SRC}/moq5" rev-parse HEAD) |"
  fi
  if wants ffmpeg; then
    echo "| FFmpeg | ${FFMPEG_REPO} | ${FFMPEG_REF} | $(git -C "${SRC}/ffmpeg" rev-parse HEAD) |"
  fi
  if wants obs; then
    echo "| OBS | ${OBS_REPO} | ${OBS_REF} | $(git -C "${SRC}/obs-studio" rev-parse HEAD) |"
    echo "| obs-moq | ${PLUGIN_REPO} | ${PLUGIN_REF} | $(git -C "${SRC}/obs-moq" rev-parse HEAD) |"
    echo "| libdatachannel | ${LIBDATACHANNEL_REPO} | ${LIBDATACHANNEL_REF} | $(git -C "${SRC}/libdatachannel" rev-parse HEAD) |"
  fi
  echo
  if wants ffmpeg; then
    # The tree identifies the sources regardless of the repository or commit
    # they were fetched from, e.g. a fork carrying the same code.
    echo "FFmpeg source tree: $(git -C "${SRC}/ffmpeg" rev-parse 'HEAD^{tree}')."
    echo
  fi
  if wants ffmpeg || wants obs; then
    # Compiled into libmoq, so it is a property of these binaries rather than
    # of the run that uses them: a benchmark comparing algorithms reads it here.
    echo "QUIC congestion control: $(cat "${SRC}/libmoq/.congestion-control")."
    echo
  fi
  echo "The latency SEI is always on; set X264_LATENCY_SEI=0 to turn it off."
} > "${OUT}/BUILDINFO.md"

log "done"
ls -l "${OUT}"
