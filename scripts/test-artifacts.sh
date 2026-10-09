#!/usr/bin/env bash
#
# test-artifacts.sh — runs inside a clean Ubuntu 26.04 container (see test.sh)
# with a build output directory at /artifacts and checks what it finds there:
#
#   FFmpeg  runs, emits the latency SEI (and none with X264_LATENCY_SEI=0), has
#           the moq muxer and no missing shared library.
#   OBS     installs with apt next to obs-moq, loads obs-moq, and a few seconds
#           recorded headless with x264 carry the latency SEI in every frame.
#           Recording exercises obs-x264 at run time, with Ubuntu's libx264.so
#           also loaded through the system FFmpeg.

set -euo pipefail
export DEBIAN_FRONTEND=noninteractive

ARTIFACTS=/artifacts
SCRIPTS="$(cd "$(dirname "$0")" && pwd)"
TEST_DATA="$(cd "${SCRIPTS}/../test" && pwd)"
WORK="$(mktemp -d)"
TESTED=0
FAILURES=0

log() { printf '\n=== %s\n' "$*"; }
fail() { echo "FAIL: $*" >&2; exit 1; }
# check fails without stopping, so a single run reports every broken piece.
check() {
  local message="$1"
  shift
  if "$@"; then
    echo "ok: ${message}"
  else
    echo "FAIL: ${message}" >&2
    FAILURES=$((FAILURES + 1))
  fi
}

apt-get update -qq >/dev/null

find_one() {
  find "${ARTIFACTS}" -maxdepth 1 -name "$1" | head -1
}

check_recording() {
  local ffmpeg="$1" recording="$2"
  "${ffmpeg}" -hide_banner -loglevel error -i "${recording}" -map 0:v:0 -c copy \
    -bsf:v h264_mp4toannexb -f h264 "${WORK}/recorded.264"
  python3 "${SCRIPTS}/check-latency-sei.py" "${WORK}/recorded.264" --any-start-code
}

FFMPEG_TARBALL="$(find_one 'ffmpeg-*-linux-x86_64.tar.gz')"
OBS_DEB="$(find_one 'obs-studio-*.deb')"
PLUGIN_DEB="$(find_one 'obs-moq-*.deb')"

apt-get install -y -qq --no-install-recommends python3 >/dev/null

FFMPEG=""
if [[ -n "${FFMPEG_TARBALL}" ]]; then
  log "FFmpeg: $(basename "${FFMPEG_TARBALL}")"
  python3 -m tarfile -e "${FFMPEG_TARBALL}" "${WORK}"
  FFMPEG="$(find "${WORK}" -maxdepth 2 -type f -name ffmpeg | head -1)"
  if ldd "${FFMPEG}" | grep "not found"; then fail "ffmpeg is missing shared libraries"; fi
  "${FFMPEG}" -hide_banner -muxers 2>/dev/null | grep -E '^\s*\S*E\s+moq\s' >/dev/null || fail "no moq muxer"
  "${FFMPEG}" -hide_banner -loglevel error -f lavfi -i testsrc=duration=2:size=320x240:rate=30 \
    -c:v libx264 -x264-params aud=1 -f h264 "${WORK}/ffmpeg-on.264"
  X264_LATENCY_SEI=0 "${FFMPEG}" -hide_banner -loglevel error -f lavfi -i testsrc=duration=2:size=320x240:rate=30 \
    -c:v libx264 -x264-params aud=1 -f h264 "${WORK}/ffmpeg-off.264"
  python3 "${SCRIPTS}/check-latency-sei.py" "${WORK}/ffmpeg-on.264"
  python3 "${SCRIPTS}/check-latency-sei.py" "${WORK}/ffmpeg-off.264" --absent
  echo "FFmpeg OK"
  TESTED=$((TESTED + 1))
fi

if [[ -n "${OBS_DEB}" ]]; then
  log "OBS: $(basename "${OBS_DEB}") + $(basename "${PLUGIN_DEB:-<no obs-moq>}")"
  [[ -n "${PLUGIN_DEB}" ]] || fail "obs-moq .deb missing next to the OBS one"
  # Any ffmpeg can read the recording back; Ubuntu's when the tarball is absent.
  remux_ffmpeg=(ffmpeg)
  [[ -n "${FFMPEG}" ]] && remux_ffmpeg=()
  apt-get install -y -qq --no-install-recommends "${OBS_DEB}" "${PLUGIN_DEB}" \
    xvfb xauth libgl1-mesa-dri "${remux_ffmpeg[@]}" >/dev/null 2>&1 || fail "apt could not install the packages"
  [[ -n "${FFMPEG}" ]] || FFMPEG=ffmpeg

  config="${HOME}/.config/obs-studio"
  profile="${config}/basic/profiles/Test"
  mkdir -p "${profile}" "${config}/basic/scenes" "${WORK}/recordings"
  cp "${TEST_DATA}/obs-scene-collection.json" "${config}/basic/scenes/Test.json"
  printf '[General]\nEnableAutoUpdates=false\n' > "${config}/global.ini"
  printf '[General]\nFirstRun=true\nConfirmOnExit=false\n[Basic]\nProfile=Test\nProfileDir=Test\nSceneCollection=Test\nSceneCollectionFile=Test.json\n' \
    > "${config}/user.ini"
  cat > "${profile}/basic.ini" <<EOF
[General]
Name=Test
[Output]
Mode=Advanced
[AdvOut]
RecType=Standard
RecEncoder=obs_x264
RecFilePath=${WORK}/recordings
RecFormat2=mkv
RecTracks=1
[Video]
BaseCX=640
BaseCY=360
OutputCX=640
OutputCY=360
FPSType=0
FPSCommon=30
EOF
  printf '{"rate_control":"CBR","bitrate":1000,"preset":"ultrafast","x264opts":"aud=1"}\n' \
    > "${profile}/recordEncoder.json"

  xvfb-run -a -s "-screen 0 1280x720x24" timeout -s TERM 25 \
    obs --startrecording --disable-updater --disable-missing-files-check \
    > "${WORK}/obs-stdout.log" 2>&1 || true

  obs_log="$(find "${config}/logs" -name '*.txt' 2>/dev/null | head -1)"
  [[ -n "${obs_log}" ]] || { tail -30 "${WORK}/obs-stdout.log"; fail "OBS did not start"; }
  check "OBS loads obs-moq" grep -q "\[obs-moq\] registered output" "${obs_log}"
  recording="$(find "${WORK}/recordings" -name '*.mkv' | head -1)"
  if [[ -n "${recording}" ]]; then
    check "OBS recording carries the latency SEI in every frame" check_recording "${FFMPEG}" "${recording}"
  else
    grep -iE "error|fail|warning" "${obs_log}" | tail -20
    check "OBS recorded something" false
  fi
  TESTED=$((TESTED + 1))
fi

(( TESTED > 0 )) || fail "nothing to test in ${ARTIFACTS}"
(( FAILURES == 0 )) || fail "${FAILURES} check(s) failed"
log "all checks passed"
