# linux-slim のビルド用イメージ。images.env の BUILD_IMAGE (Debian 13) に、組む道具だけを足す。
# 依存 (slim/sources.txt) と FFmpeg は build.sh がコンテナの中で組むので、ここには入れない。
# 道具の版は build.sh が tools.json に書き、package.sh が .json に写す
ARG BUILD_IMAGE
FROM ${BUILD_IMAGE}

RUN set -eux; \
    apt-get update; \
    DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
        build-essential nasm cmake meson ninja-build pkgconf git jq xz-utils ca-certificates; \
    rm -rf /var/lib/apt/lists/*
