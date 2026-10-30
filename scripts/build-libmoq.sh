#!/usr/bin/env bash
#
# build-libmoq.sh SRC PREFIX DEPS_DIR — builds libmoq (qualabs/moq5) with the
# service tier, the CMAF packager and codec signaling, which the ffmpeg moq
# muxer and the obs-moq plugin need, and installs it into PREFIX.
#
# libmoq is built in picoquic source-tree mode (it needs picoquic's private
# headers), so its consumers must also see MOQ_PICOQUIC_SOURCE_DIR
# (DEPS_DIR/picoquic/picoquic) and MOQ_PICOTLS_PREFIX
# (DEPS_DIR/picoquic/picotls/build).
#
# Everything is static and PIC: ffmpeg links it into a mostly static binary and
# obs-moq into a shared object.
#
# MOQ_CONGESTION_CONTROL picks the congestion control the service tier's QUIC
# connections run on -- bbr (libmoq's default), bbr1, newreno, cubic, dcubic,
# prague, fastcc or c4. It is baked into libmoq, so ffmpeg and obs-moq both
# inherit whatever this build chose; a sweep rebuilds with another value.

set -euo pipefail

SRC="$(cd "$1" && pwd)"
PREFIX="$2"
DEPS_DIR="$3"
PICOQUIC_DEPS="${DEPS_DIR}/picoquic"

MOQ_DEPS_DIR="${PICOQUIC_DEPS}" CFLAGS="${CFLAGS:+${CFLAGS} }-fPIC" \
  "${SRC}/scripts/setup_picoquic_deps.sh" >/dev/null

cmake -S "${SRC}" -B "${DEPS_DIR}/build" -G Ninja \
  -DCMAKE_BUILD_TYPE=RelWithDebInfo \
  -DCMAKE_INSTALL_PREFIX="${PREFIX}" \
  -DCMAKE_POSITION_INDEPENDENT_CODE=ON \
  -DMOQ_BUILD_SERVICE=ON \
  -DMOQ_SERVICE_CONGESTION_CONTROL="${MOQ_CONGESTION_CONTROL:-bbr}" \
  -DMOQ_BUILD_MSF=ON \
  -DMOQ_BUILD_CMAF=ON \
  -DMOQ_BUILD_CMAF_PACKAGER=ON \
  -DMOQ_BUILD_LOC=ON \
  -DMOQ_BUILD_MEDIA_OBJECT=ON \
  -DMOQ_BUILD_CODEC_SIGNALING=ON \
  -DMOQ_BUILD_ADAPTER_PICOQUIC=ON \
  -DMOQ_BUILD_ADAPTER_PICO_WT=ON \
  -DMOQ_BUILD_PQ_THREADED=ON \
  -DMOQ_BUILD_PICO_WT_MANAGED=ON \
  -DMOQ_BUILD_TESTS=OFF \
  -DMOQ_BUILD_EXAMPLES=OFF \
  -DMOQ_PICOQUIC_SOURCE_DIR="${PICOQUIC_DEPS}/picoquic" \
  -DMOQ_PICOTLS_PREFIX="${PICOQUIC_DEPS}/picotls/build"
cmake --build "${DEPS_DIR}/build" --parallel
cmake --install "${DEPS_DIR}/build"

# The installed FindPicoquic.cmake includes MoqPicoquicProjectPolicy.cmake from
# its own directory, but moq5 (PR 12 as of cdc5ab18) does not install it, so
# consumers such as obs-moq fail to configure. Install it ourselves while
# upstream misses it.
CMAKE_DIR="${PREFIX}/lib/cmake/libmoq"
if grep -q MoqPicoquicProjectPolicy "${CMAKE_DIR}/FindPicoquic.cmake" 2>/dev/null \
   && [[ ! -f "${CMAKE_DIR}/MoqPicoquicProjectPolicy.cmake" ]]; then
  cp "${SRC}/cmake/MoqPicoquicProjectPolicy.cmake" "${CMAKE_DIR}/"
fi

