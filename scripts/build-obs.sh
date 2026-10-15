#!/usr/bin/env bash
#
# build-obs.sh OBS_SRC PLUGIN_SRC X264_PREFIX LIBMOQ_PREFIX OUT_DIR — builds OBS
# with obs-x264 linked against the moq-x264 build, plus the obs-moq plugin
# against that same OBS, and leaves one .deb of each in OUT_DIR. No OBS code is
# changed.
#
# OBS is built and packaged with its own .github/scripts/build-ubuntu and
# package-ubuntu (CEF, apt dependencies, CPack). x264 gets in through
# pkg-config: FindLibx264 searches the pkg-config hints before the system paths,
# so with only libx264.a in X264_PREFIX it links that one statically and its
# x264.h wins over /usr/include. The check below fails if that ever changes.
#
# The plugin is built against the OBS install tree rather than the obs-studio
# PPA its own CI uses; dpkg-shlibdeps is pointed at that tree to resolve
# libobs when packaging it. MOQ_PICOQUIC_SOURCE_DIR and MOQ_PICOTLS_PREFIX must be
# set, as build-libmoq.sh prints them.
#
# With LIBDATACHANNEL_PREFIX set, OBS's WHIP output (obs-webrtc.so) is built
# too; see the second configure below for why it takes one.

set -euo pipefail

OBS_SRC="$(cd "$1" && pwd)"
PLUGIN_SRC="$(cd "$2" && pwd)"
X264_PREFIX="$(cd "$3" && pwd)"
LIBMOQ_PREFIX="$(cd "$4" && pwd)"
OUT_DIR="$5"
CONFIG=RelWithDebInfo
TARGET=ubuntu-x86_64

: "${MOQ_PICOQUIC_SOURCE_DIR:?}" "${MOQ_PICOTLS_PREFIX:?}"
command -v zsh >/dev/null || sudo apt-get install -y --no-install-recommends zsh

# OBS's scripts refuse to run unless CI is set. --exclude-libs keeps every
# symbol of libx264.a local to obs-x264.so (x264's asm routines are global), so
# the Ubuntu libx264.so that the system FFmpeg loads cannot interpose them.
cd "${OBS_SRC}"
# LDFLAGS only reaches CMake on the first configure of a build tree.
grep -q -- '--exclude-libs,libx264.a' build_ubuntu/CMakeCache.txt 2>/dev/null || rm -rf build_ubuntu
CI=1 PKG_CONFIG_PATH="${X264_PREFIX}/lib/pkgconfig${PKG_CONFIG_PATH:+:${PKG_CONFIG_PATH}}" \
  LDFLAGS="-Wl,--exclude-libs,libx264.a${LDFLAGS:+ ${LDFLAGS}}" \
  .github/scripts/build-ubuntu --target "${TARGET}" --config "${CONFIG}"

# OBS's ubuntu preset pins ENABLE_WEBRTC=false, and a preset cache variable is
# applied on every configure, so it cannot be overridden through build-ubuntu
# (which hardcodes its own cmake line). Re-configuring the tree it just
# produced does override it: an explicit -D on the command line wins, the rest
# of the cache is reused, and only obs-webrtc and the relink get built.
# LibDataChannel_DIR is used instead of CMAKE_PREFIX_PATH so the paths OBS set
# for CEF and its other dependencies are left alone.
OBS_INSTALL="${OBS_SRC}/build_ubuntu/install/${CONFIG}"
if [[ -n "${LIBDATACHANNEL_PREFIX:-}" ]]; then
  LIBDATACHANNEL_CMAKE_DIR="$(cat "${LIBDATACHANNEL_PREFIX}/.cmake-dir")"
  cmake -S . -B build_ubuntu \
    -DENABLE_WEBRTC:BOOL=ON \
    -DLibDataChannel_DIR="${LIBDATACHANNEL_CMAKE_DIR}"
  cmake --build build_ubuntu --config "${CONFIG}" --parallel
  cmake --install build_ubuntu --prefix "${OBS_INSTALL}"
  find "${OBS_INSTALL}" -name obs-webrtc.so | grep -q . \
    || { echo "obs-webrtc.so was not built despite LIBDATACHANNEL_PREFIX" >&2; exit 1; }
fi

OBS_X264="$(find "${OBS_INSTALL}" -name obs-x264.so | head -1)"
[[ -n "${OBS_X264}" ]] || { echo "obs-x264.so was not built" >&2; exit 1; }
# ldd would also list the libx264.so that Ubuntu's FFmpeg pulls in through
# libobs, so only direct dependencies count. x264 must also stay unexported, or
# that system libx264 could interpose its calls at run time.
if objdump -p "${OBS_X264}" | grep -E 'NEEDED +libx264' >/dev/null; then
  echo "obs-x264.so links a shared libx264 instead of moq-x264" >&2
  exit 1
fi
if nm -D --defined-only "${OBS_X264}" | grep -E ' x264_' >/dev/null; then
  echo "obs-x264.so exports x264 symbols; a system libx264 could interpose them" >&2
  exit 1
fi
grep -qa "X264_LATENCY_SEI=" "${OBS_X264}" \
  || { echo "obs-x264.so does not carry the latency SEI x264" >&2; exit 1; }

# package-ubuntu renames its packages with a glob that also matches the renamed
# ones, so packages left by an earlier run in a kept tree (run.sh --dev) make
# it fail. Start from none; the same goes for the plugin's.
find build_ubuntu -maxdepth 1 -name 'obs-studio-*' \
  \( -name '*.deb' -o -name '*.ddeb' -o -name '*.sha256' -o -name '*-sources.tar.*' \) -delete
find "${PLUGIN_SRC}" -name '*.deb' -not -path '*/_CPack_Packages/*' -delete

CI=1 .github/scripts/package-ubuntu --target "${TARGET}" --config "${CONFIG}" --package

# OBS loads plugins from its own install prefix, so the plugin package uses it.
OBS_PREFIX="$(sed -n 's/^CMAKE_INSTALL_PREFIX:PATH=//p' "${OBS_SRC}/build_ubuntu/CMakeCache.txt")"

cd "${PLUGIN_SRC}"
cmake -S . -B build_x86_64 --preset ubuntu-x86_64 \
  -DCMAKE_PREFIX_PATH="${OBS_INSTALL};${LIBMOQ_PREFIX}" \
  -DCMAKE_INSTALL_PREFIX="${OBS_PREFIX}" \
  -DCPACK_PACKAGING_INSTALL_PREFIX="${OBS_PREFIX}" \
  -DENABLE_FRONTEND_API=OFF \
  -DENABLE_QT=OFF \
  -DCMAKE_COMPILE_WARNING_AS_ERROR=OFF \
  -DMOQ_BUILD_ADAPTER_PICO_WT=ON \
  -DMOQ_PICOQUIC_SOURCE_DIR="${MOQ_PICOQUIC_SOURCE_DIR}" \
  -DMOQ_PICOTLS_PREFIX="${MOQ_PICOTLS_PREFIX}" \
  -DCPACK_DEBIAN_PACKAGE_SHLIBDEPS_PRIVATE_DIRS="$(dirname "$(find "${OBS_INSTALL}" -name 'libobs.so*' | head -1)")"
cmake --build build_x86_64 --config "${CONFIG}"
cmake --build build_x86_64 --config "${CONFIG}" --target package

mkdir -p "${OUT_DIR}"
find "${OBS_SRC}/build_ubuntu" -maxdepth 1 -name '*.deb' ! -name '*dbgsym*' -exec cp {} "${OUT_DIR}/" \;
find "${PLUGIN_SRC}" -path '*/_CPack_Packages' -prune -o -name '*.deb' -print -exec cp {} "${OUT_DIR}/" \;
ls -l "${OUT_DIR}"
(( $(find "${OUT_DIR}" -name '*.deb' | wc -l) >= 2 )) \
  || { echo "expected an OBS and an obs-moq .deb in ${OUT_DIR}" >&2; exit 1; }
