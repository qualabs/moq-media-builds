# Build environment for moq-x264, libmoq (qualabs/moq5), FFmpeg
# (qualabs/moq-mpeg) and OBS (openmoq/obs-studio + obs-moq). The binaries
# target the Ubuntu release below: the FFmpeg binary needs its glibc and the
# .deb files its packages.
#
# libmoq needs git, cmake, ninja, a C compiler and the OpenSSL headers; moq5's
# own setup_picoquic_deps.sh fetches and builds picoquic and picotls at the
# revisions it pins.
#
# OBS's own build script installs the rest of its apt dependencies at run time,
# so they always match the OBS revision being built. libnspr4, libnss3 and
# libxrandr2 are runtime libraries of OBS's prebuilt CEF that its scripts take
# for granted (GitHub's Ubuntu runners ship them).

FROM --platform=linux/amd64 ubuntu:26.04

ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update && apt-get install -y --no-install-recommends \
      build-essential ca-certificates cmake curl file git jq lsb-release \
      nasm ninja-build pkg-config python3 sudo zsh \
      libjitterentropy3-dev libopus-dev libssl-dev libzstd-dev zlib1g-dev \
      libcurl4-openssl-dev libsrt-openssl-dev \
      libarchive-tools \
      libnspr4 libnss3 libxrandr2 \
    && rm -rf /var/lib/apt/lists/*

COPY docker/tar /usr/local/bin/tar

COPY scripts/ /opt/moq-media-builds/scripts/

WORKDIR /work
VOLUME ["/out"]
ENTRYPOINT ["/opt/moq-media-builds/scripts/build-all.sh"]
