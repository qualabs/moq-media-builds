#!/usr/bin/env bash
#
# build-x264.sh SRC PREFIX — builds moq-x264 as a static, PIC libx264.a (plus
# headers, x264.pc and the CLI) into PREFIX and checks the latency SEI with the
# CLI: every frame carries it by default and none with X264_LATENCY_SEI=0.
#
# PIC because OBS links it into the obs-x264 plugin, a shared object.

set -euo pipefail

SRC="$(cd "$1" && pwd)"
PREFIX="$2"
SCRIPTS="$(cd "$(dirname "$0")" && pwd)"

grep -q "latency_sei_write" "${SRC}/encoder/encoder.c" \
  || { echo "${SRC} does not carry the latency SEI patch" >&2; exit 1; }

cd "${SRC}"
./configure --prefix="${PREFIX}" --enable-static --enable-pic \
  --disable-lavf --disable-swscale --disable-ffms --disable-gpac --disable-lsmash
make -j"$(nproc)"
make install

WORK="$(mktemp -d)"
head -c $((320 * 240 * 3 * 90 / 2)) /dev/urandom > "${WORK}/input.yuv"
"${PREFIX}/bin/x264" --quiet --aud --bframes 2 --input-res 320x240 --fps 30 \
  -o "${WORK}/on.264" "${WORK}/input.yuv"
X264_LATENCY_SEI=0 "${PREFIX}/bin/x264" --quiet --aud --input-res 320x240 --fps 30 \
  -o "${WORK}/off.264" "${WORK}/input.yuv"
python3 "${SCRIPTS}/check-latency-sei.py" "${WORK}/on.264"
python3 "${SCRIPTS}/check-latency-sei.py" "${WORK}/off.264" --absent
rm -rf "${WORK}"
