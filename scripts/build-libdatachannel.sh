#!/usr/bin/env bash
#
# build-libdatachannel.sh SRC PREFIX — builds libdatachannel and installs it
# into PREFIX so OBS can be configured with ENABLE_WEBRTC=ON.
#
# Ubuntu packages no libdatachannel, which is exactly why OBS's own ubuntu
# preset sets ENABLE_WEBRTC=false and the stock .deb carries no obs-webrtc.so.
# Building it here is the whole reason the WHIP output becomes available.
#
# It is built static, with position-independent code so obs-webrtc.so can link
# it in: the .deb then gains no new runtime dependency beyond the system
# OpenSSL that libdatachannel already uses. OBS drives WHIP signalling over
# libcurl and only uses the PeerConnection side, so the WebSocket client, the
# examples and the tests all stay out.

set -euo pipefail

SRC="$(cd "$1" && pwd)"
mkdir -p "$2"
PREFIX="$(cd "$2" && pwd)"

cmake -S "${SRC}" -B "${SRC}/build" -G Ninja \
  -DCMAKE_BUILD_TYPE=RelWithDebInfo \
  -DCMAKE_INSTALL_PREFIX="${PREFIX}" \
  -DCMAKE_POSITION_INDEPENDENT_CODE=ON \
  -DBUILD_SHARED_LIBS=OFF \
  -DNO_WEBSOCKET=ON \
  -DNO_EXAMPLES=ON \
  -DNO_TESTS=ON
cmake --build "${SRC}/build"
cmake --install "${SRC}/build"

# OBS finds it through this installed CMake package; build-obs.sh points
# LibDataChannel_DIR at the directory holding it.
CONFIG_DIR="$(dirname "$(find "${PREFIX}" -name LibDataChannelConfig.cmake | head -1)")"
[[ -n "${CONFIG_DIR}" && -d "${CONFIG_DIR}" ]] \
  || { echo "libdatachannel installed no CMake package under ${PREFIX}" >&2; exit 1; }
CONFIG="${CONFIG_DIR}/LibDataChannelConfig.cmake"

# Upstream's config is only PACKAGE_INIT plus the targets include: it declares
# no dependency of its own. That works for a shared build, where the library
# resolves its own, but a static one exports Threads::Threads in its link
# interface, and a consumer that has not itself called find_package(Threads)
# cannot even configure. obs-webrtc is such a consumer — the find_package in
# OBS lives in libobs/, a sibling directory whose imported targets it does not
# inherit — so complete the package here rather than patch OBS.
if ! grep -q 'find_dependency(Threads)' "${CONFIG}"; then
  sed -i '/LibDataChannelTargets\.cmake/i\
include(CMakeFindDependencyMacro)\
find_dependency(Threads)\
find_dependency(OpenSSL)' "${CONFIG}"
fi

# Configure a throwaway consumer exactly as plugins/obs-webrtc does. Catching a
# broken package here costs a second; catching it inside the OBS build costs
# the whole build.
PROBE="${SRC}/.find-package-probe"
rm -rf "${PROBE}" && mkdir -p "${PROBE}"
cat > "${PROBE}/CMakeLists.txt" <<'PROBE_EOF'
cmake_minimum_required(VERSION 3.28)
project(ldc_probe CXX)
find_package(LibDataChannel 0.20 REQUIRED)
if(NOT TARGET LibDataChannel::LibDataChannel)
  message(FATAL_ERROR "LibDataChannel::LibDataChannel is missing")
endif()
# A module that links it, like obs-webrtc.so. The probe has to link: a missing
# target in the imported link interface is only reported at generate time, so a
# find_package on its own would pass and the breakage would surface later.
add_library(probe MODULE probe.cpp)
target_link_libraries(probe PRIVATE LibDataChannel::LibDataChannel)
PROBE_EOF
cat > "${PROBE}/probe.cpp" <<'PROBE_EOF'
// What whip-output.cpp instantiates, so the headers and the archive are
// exercised and not merely found.
#include <rtc/rtc.hpp>
#include <memory>
extern "C" void probe_entry();
void probe_entry() {
    auto cfg = std::make_shared<rtc::RtpPacketizationConfig>(
        1u, "probe", 96, rtc::H264RtpPacketizer::ClockRate);
    auto pk = std::make_shared<rtc::H264RtpPacketizer>(
        rtc::H264RtpPacketizer::Separator::StartSequence, cfg, 1200);
    (void)pk;
}
PROBE_EOF
cmake -S "${PROBE}" -B "${PROBE}/build" -G Ninja -DLibDataChannel_DIR="${CONFIG_DIR}" >/dev/null \
  || { echo "the installed libdatachannel package does not configure; OBS would fail the same way" >&2; exit 1; }
cmake --build "${PROBE}/build" >/dev/null \
  || { echo "a module cannot link the installed libdatachannel; OBS would fail the same way" >&2; exit 1; }

echo "${CONFIG_DIR}" > "${PREFIX}/.cmake-dir"
echo "libdatachannel CMake package: ${CONFIG_DIR}"
