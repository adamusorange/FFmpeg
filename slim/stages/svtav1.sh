#!/bin/bash
# BtbN の scripts.d/50-svtav1.sh と同じ組み方 (LTO なし、AVX-512 の経路あり)。
# LTO の .a は FFmpeg の DLL に静的に繋ぐときリンカーのプラグインが要るので、BtbN と同じく切る。
# AVX-512 の経路は実行時に CPU を見て選ぶので、持たない CPU でも動く

ffbuild_dockerbuild() {
    tar xf /slim/sources/svtav1.tar.* --strip-components=1

    mkdir build && cd build

    cmake -DCMAKE_TOOLCHAIN_FILE="$FFBUILD_CMAKE_TOOLCHAIN" -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$FFBUILD_PREFIX" \
        -DBUILD_SHARED_LIBS=OFF -DBUILD_TESTING=OFF -DBUILD_APPS=OFF -DENABLE_AVX512=ON -DSVT_AV1_LTO=OFF \
        ..
    make -j"$(nproc)"
    make install DESTDIR="$FFBUILD_DESTDIR"
}
