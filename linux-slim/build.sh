#!/bin/bash
# Linux (x86-64) 向けの FFmpeg を、LGPL の .so と ffmpeg のコマンドに組む (linux-slim の構成)。
# run.sh が、ビルド用イメージ (Dockerfile) のコンテナの中で root で回す。
# 依存 (slim/sources.txt) を静的に組んで .so に抱え、FFmpeg を --prefix=/usr/local で組む。
#
# 引数: <依存の tarball の置き場> <FFmpeg のソース> <出力の置き場>
#   tarball は <名前>.tar.xz か .tar.gz (fetch-sources.sh が SHA-256 を確かめて置く)
# 環境変数:
#   LINUX_DEPS    組む依存の名前 (slim/sources.txt の名前)。この順に組む
#   FF_CONFIGURE  部品の選び方 (configure.txt を展開したもの)
# 出力:
#   <出力>/root/usr/local/{bin,lib,include}  make install の中身 (DESTDIR)
#   <出力>/configure-command.txt               configure に渡した引数
#   <出力>/tools.json                          組んだ道具の版
set -euo pipefail

sources="$(realpath "$1")"
src="$(realpath "$2")"
out="$(realpath -m "$3")"
: "${LINUX_DEPS:?}" "${FF_CONFIGURE:?}"
prefix=/usr/local

# 組むのはコンテナの中 (手元ではソースと出力が Windows のフォルダで、そこで組むと遅い)
work=/work
rm -rf "$work"
mkdir -p "$work"
rm -rf "$out/root"
mkdir -p "$out"

# FFmpeg は版の表示を git describe で決める。マウントしたソースは持ち主が root でないので、git が読むのを許す
git config --global --add safe.directory '*'

gcc --version | head -1

# 依存は静的ライブラリにして .so に抱える。.so に入るので PIC で組む
deps="$work/deps"
mkdir -p "$deps"
# イメージの .pc を拾わない
export PKG_CONFIG_LIBDIR="$deps/lib/pkgconfig"
unset PKG_CONFIG_PATH

# 組み方は slim/stages/ と同じ (BtbN の scripts.d に合わせたもの)。違いは PIC で組むことだけ
build_zlib() {
    CFLAGS="-O3 -fPIC" ./configure --prefix="$deps" --static
    make -j"$(nproc)"
    make install
}

# OpenMP なし (slim/stages/soxr.sh)
build_soxr() {
    # 古い cmake_minimum_required を、いまの CMake が受け付ける形にする
    sed -i 's/VERSION 3.1 /VERSION 3.1...3.10 /g' CMakeLists.txt
    cmake -S . -B build -G Ninja \
        -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$deps" -DCMAKE_POSITION_INDEPENDENT_CODE=ON \
        -DWITH_OPENMP=OFF -DWITH_LSR_BINDINGS=OFF \
        -DBUILD_TESTS=OFF -DBUILD_EXAMPLES=OFF -DBUILD_SHARED_LIBS=OFF
    cmake --build build
    cmake --install build
}

# 使わない道具とテストは組まない。Debian の meson は既定で lib/x86_64-linux-gnu に置くので lib にする
build_dav1d() {
    meson setup build --prefix="$deps" --libdir=lib --buildtype=release --default-library=static -Db_staticpic=true \
        -Denable_tools=false -Denable_tests=false
    ninja -C build
    ninja -C build install
}

# ヘッダーと .pc を置くだけ。NVENC・NVDEC の本体はドライバーで、実行時に読み込む。SDK 13.0 はドライバー 570 以上で動く
build_ffnvcodec() {
    make PREFIX="$deps" install
}

# 正式リリースの tarball は configure と DNN の重みを含むので、autogen.sh は回さない
build_opus() {
    ./configure --prefix="$deps" --disable-shared --enable-static --with-pic \
        --disable-extra-programs --disable-doc
    make -j"$(nproc)"
    make install
}

# 使うのはエンコーダーだけなので、フロントエンドとデコーダーは組まない
build_lame() {
    CFLAGS="-O3 -DNDEBUG" ./configure --prefix="$deps" --disable-shared --enable-static --with-pic \
        --disable-cpml --disable-frontend --disable-decoder
    make -j"$(nproc)"
    make install
}

# LTO なし (slim/stages/svtav1.sh)。SVT-AV1 は常に -fPIC で組むが、ほかの依存とそろえて明示する
build_svtav1() {
    cmake -S . -B build -G Ninja \
        -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$deps" -DCMAKE_INSTALL_LIBDIR=lib \
        -DCMAKE_POSITION_INDEPENDENT_CODE=ON \
        -DBUILD_SHARED_LIBS=OFF -DBUILD_TESTING=OFF -DBUILD_APPS=OFF -DENABLE_AVX512=ON -DSVT_AV1_LTO=OFF
    cmake --build build
    cmake --install build
}

for name in $LINUX_DEPS; do
    echo "== ${name}"
    tarball="$(find "$sources" -maxdepth 1 -name "${name}.tar.*" | head -1)"
    test -n "$tarball"
    mkdir "$work/$name"
    tar xf "$tarball" -C "$work/$name" --strip-components=1
    (cd "$work/$name" && "build_${name}") < /dev/null
done
find "$deps" -type f | sort

echo "== ffmpeg"
# 置き場と依存の在りか。部品の選び方は FF_CONFIGURE (後に書いた引数が勝つので、後ろに置く)
args=(
    --prefix="$prefix"
    --pkg-config=pkg-config --pkg-config-flags=--static
    --extra-cflags="-I$deps/include" --extra-ldflags="-L$deps/lib"
    # configure は libsoxr を -lsoxr だけで確かめるが、静的な libsoxr は libm を要る
    --extra-libs=-lm
)
set -f
# shellcheck disable=SC2206 # FF_CONFIGURE は空白で区切り、引用符を持たない
args+=($FF_CONFIGURE)
set +f
# 記録用。引用が要る引数だけを引用する
command=./configure
for arg in "${args[@]}"; do
    if [[ "$arg" =~ ^[A-Za-z0-9_./=,:+@*-]+$ ]]; then
        command+=" ${arg}"
    else
        command+=" $(printf '%q' "$arg")"
    fi
done
echo "$command" > "$out/configure-command.txt"

mkdir "$work/ffmpeg"
cd "$work/ffmpeg"
"$src/configure" "${args[@]}"
make -j"$(nproc)"
make install DESTDIR="$work/root"

# 版の表示はタグで決まる (git describe)。DamukoPla の取り込みは版の表示がタグで始まることを確かめる
grep FFMPEG_VERSION libavutil/ffversion.h

# 使わないもの (examples と、ffmpeg のプリセット) は配らない
rm -rf "$work/root$prefix/share"
cp -a "$work/root" "$out/"
find "$out/root" | sort

# 組んだ道具の版 (Debian のパッケージの版)
dpkg-query -W -f '${Package}\t${Version}\n' gcc binutils libc6-dev make nasm cmake meson ninja-build pkgconf \
    | jq -Rn '[inputs | split("\t") | { (.[0]): .[1] }] | add' > "$out/tools.json"
cat "$out/tools.json"
