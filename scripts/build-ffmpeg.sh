#!/usr/bin/env bash
#
# build-ffmpeg.sh SRC X264_PREFIX LIBMOQ_PREFIX — builds ffmpeg (qualabs/moq-mpeg)
# in-tree against the moq-x264 build in X264_PREFIX, without changing ffmpeg's
# code, and checks the latency SEI end to end through libx264.
#
# Every third-party library is linked statically (x264, opus, OpenSSL, libmoq
# and its picoquic/picotls), so the binary only needs glibc, zlib, zstd and the
# C runtime of the Ubuntu release it was built on. ld picks a .so over a .a in
# the same directory, so the .a files go first in -L through a directory that
# only holds them.

set -euo pipefail

SRC="$(cd "$1" && pwd)"
X264_PREFIX="$(cd "$2" && pwd)"
LIBMOQ_PREFIX="$(cd "$3" && pwd)"
SCRIPTS="$(cd "$(dirname "$0")" && pwd)"
SYSTEM_LIBS="/usr/lib/$(gcc -print-multiarch)"
STATIC_LIBS="${SRC}/.static-libs"

rm -rf "${STATIC_LIBS}"
mkdir -p "${STATIC_LIBS}"

for lib in "${X264_PREFIX}/lib/libx264.a" \
           "${SYSTEM_LIBS}/libopus.a" \
           "${SYSTEM_LIBS}/libssl.a" \
           "${SYSTEM_LIBS}/libcrypto.a"; do
  [[ -f "${lib}" ]] || { echo "missing ${lib}" >&2; exit 1; }
  ln -s "${lib}" "${STATIC_LIBS}/"
done

# libmoq's .pc asks for a bare -lcrypto, so the private dependencies of Ubuntu's
# static libcrypto (jitterentropy, zlib, zstd) come from libcrypto.pc itself.
EXTRA_LIBS="$(pkg-config --static --libs libcrypto)"
MOQ_FLAGS=()
if [[ -f "${SRC}/libavformat/moqenc.c" ]]; then
  MOQ_FLAGS=(--enable-libmoq)
  # libmoq-service.pc does not list codec-signaling nor the CMAF packager.
  EXTRA_LIBS="-L${LIBMOQ_PREFIX}/lib -lmoq-codec-signaling -lmoq-cmaf-packager ${EXTRA_LIBS}"
fi

CONFIGURE_ARGS=(
  --pkg-config-flags=--static
  --enable-gpl
  --enable-version3
  --enable-libx264
  --enable-libopus
  --enable-libsrt
  --enable-openssl
  "${MOQ_FLAGS[@]}"
  --disable-shared
  --enable-static
  --disable-debug
  --disable-doc
  --disable-ffplay
  --disable-autodetect
  --enable-zlib
  --enable-pthreads
  --extra-cflags="-I${X264_PREFIX}/include"
  --extra-ldflags="-L${STATIC_LIBS}"
  --extra-libs="${EXTRA_LIBS}"
)

cd "${SRC}"
CONFIGURE_STAMP="ffbuild/.configure-args"
if [[ -f ffbuild/config.mak && "$(cat "${CONFIGURE_STAMP}" 2>/dev/null)" == "${CONFIGURE_ARGS[*]}" ]]; then
  echo "ffmpeg configure up to date"
else
  PKG_CONFIG_PATH="${X264_PREFIX}/lib/pkgconfig:${LIBMOQ_PREFIX}/lib/pkgconfig" \
    ./configure "${CONFIGURE_ARGS[@]}" || { tail -60 ffbuild/config.log; exit 1; }
  echo "${CONFIGURE_ARGS[*]}" > "${CONFIGURE_STAMP}"
fi
# make does not track the external .a files, so the binaries are always relinked.
rm -f ffmpeg ffprobe ffmpeg_g ffprobe_g
make -j"$(nproc)"

if (( ${#MOQ_FLAGS[@]} )); then
  ./ffmpeg -hide_banner -muxers 2>/dev/null | grep -E '^\s*\S*E\s+moq\s' >/dev/null \
    || { echo "the moq muxer is missing" >&2; exit 1; }
fi

WORK="$(mktemp -d)"
./ffmpeg -hide_banner -loglevel error -f lavfi -i testsrc=duration=3:size=320x240:rate=30 \
  -c:v libx264 -x264-params aud=1 -f h264 "${WORK}/on.264"
X264_LATENCY_SEI=0 ./ffmpeg -hide_banner -loglevel error -f lavfi -i testsrc=duration=3:size=320x240:rate=30 \
  -c:v libx264 -x264-params aud=1 -f h264 "${WORK}/off.264"
python3 "${SCRIPTS}/check-latency-sei.py" "${WORK}/on.264"
python3 "${SCRIPTS}/check-latency-sei.py" "${WORK}/off.264" --absent
rm -rf "${WORK}"

echo "dynamic dependencies of ffmpeg:"
ldd ./ffmpeg
