#!/bin/bash
# Windows (x86-64) 向けの FFmpeg を clang-cl で静的ライブラリに組む。DamukoPla の本体 (MSVC の ABI、静的 CRT) へ繋ぐもの。
# MSYS2 (UCRT64) の bash で回す。Visual Studio の環境 (vcvars64) と clang-cl の場所は run.ps1 が渡す。
#
# 引数: <依存の tarball の置き場> <FFmpeg のソース> <作業の置き場> <出力の置き場>
#   tarball は <名前>.tar.xz か .tar.gz (linux-slim/fetch-sources.sh が SHA-256 を確かめて置く)。作業の置き場は空であること
# 環境変数:
#   LLVM_BIN      clang-cl・lld-link・llvm-lib などのあるフォルダ (Windows の形のパス)
#   FF_VERSION    版の表示 (ソースの git describe)
#   FF_CONFIGURE  部品の選び方 (slim/configure.txt を展開したもの)
# 出力: <出力>/include (libav* のヘッダー)、<出力>/lib/*.lib (FFmpeg 6 本、依存 6 本、ffmpeg コマンドの中身 fftools.lib)、
#       <作業>/configure-command.txt (configure に渡した引数)
#
# C ランタイムの指定はライブラリに持たせない (-Zl)。同じものを Release (/MT) と Debug (/MTd) の両方へ繋げる。
set -euo pipefail

sources="$(realpath "$(cygpath -u "$1")")"
src="$(realpath "$(cygpath -u "$2")")"
work="$(realpath -m "$(cygpath -u "$3")")"
out="$(realpath -m "$(cygpath -u "$4")")"
: "${LLVM_BIN:?}" "${FF_VERSION:?}" "${FF_CONFIGURE:?}" "${VCToolsInstallDir:?}" "${WindowsSdkVerBinPath:?}"

mkdir -p "$work"
if [[ -n "$(ls -A "$work")" ]]; then
    echo "作業の置き場が空ではありません: ${work}"
    exit 1
fi

# MSYS2 の link.exe や、ランナーの PATH にある別の clang を掴まないよう、使うものだけを並べる
llvm="$(cygpath -u "$LLVM_BIN")"
export PATH="$llvm:$(cygpath -u "$VCToolsInstallDir")bin/Hostx64/x64:$(cygpath -u "$WindowsSdkVerBinPath")x64:/ucrt64/bin:/usr/bin:/bin"
# clang-cl と lib の引数を、パスと見て書き換えさせない
export MSYS2_ARG_CONV_EXCL='-D;-I;-clang;-Fo;-out'
unset MSYSTEM_PREFIX || true
clang-cl --version | head -1

# MSYS2 の道具へは / 始まりの形、clang-cl と CMake へは C:/ の形で渡す
deps="$work/deps"
deps_win="$(cygpath -m "$deps")"
mkdir -p "$deps/include" "$deps/lib/pkgconfig"
export PKG_CONFIG_LIBDIR="$deps/lib/pkgconfig"
unset PKG_CONFIG_PATH

# -Zl で組むと、configure や CMake が試しに組む exe も C ランタイムを引かなくなる。そちらにだけ名指しで渡す
crt_link=(-defaultlib:libcmt -defaultlib:oldnames)

cmake_args=(
    -G Ninja -DCMAKE_BUILD_TYPE=Release
    -DCMAKE_C_COMPILER=clang-cl -DCMAKE_CXX_COMPILER=clang-cl -DCMAKE_LINKER=lld-link
    "-DCMAKE_AR=$(cygpath -m "$llvm/llvm-lib.exe")"
    -DCMAKE_POLICY_DEFAULT_CMP0091=NEW -DCMAKE_MSVC_RUNTIME_LIBRARY=MultiThreaded
    "-DCMAKE_C_FLAGS=-Zl" "-DCMAKE_CXX_FLAGS=-Zl"
    "-DCMAKE_C_FLAGS_RELEASE=-clang:-O3 -DNDEBUG" "-DCMAKE_CXX_FLAGS_RELEASE=-clang:-O3 -DNDEBUG"
    "-DCMAKE_EXE_LINKER_FLAGS=${crt_link[*]}"
    "-DCMAKE_INSTALL_PREFIX=$deps_win" -DCMAKE_INSTALL_LIBDIR=lib -DBUILD_SHARED_LIBS=OFF
)
meson_args=(
    "--prefix=$deps_win" --libdir=lib --buildtype=release --default-library=static -Db_vscrt=mt
    "-Dc_link_args=${crt_link[*]}"
)

# meson は環境変数で道具を選ぶ。渡さないと、黙って MSVC の cl で組む (dav1d が遅くなる) ので、組む前に確かめる
meson_setup() {
    CC=clang-cl CXX=clang-cl AR=llvm-lib CC_LD=lld-link meson setup build "${meson_args[@]}" "$@"
    if ! grep -q 'clang-cl' build/compile_commands.json || grep -qE '"command": "\\?"?([^" ]*[\\/])?cl(\.exe)?\\?"? ' build/compile_commands.json; then
        echo "meson が clang-cl を使っていません"
        exit 1
    fi
}

build_zlib() {
    cmake -S . -B build "${cmake_args[@]}" -DZLIB_BUILD_SHARED=OFF -DZLIB_BUILD_TESTING=OFF
    cmake --build build
    cmake --install build
    # 静的な zlib は zs.lib の名前で出る。FFmpeg の configure は zlib.lib を探す
    mv "$deps/lib/zs.lib" "$deps/lib/zlib.lib"
}

# slim/stages/soxr.sh と同じく OpenMP なし
build_soxr() {
    sed -i 's/VERSION 3.1 /VERSION 3.1...3.10 /g' CMakeLists.txt
    cmake -S . -B build "${cmake_args[@]}" -DCMAKE_POLICY_VERSION_MINIMUM=3.5 \
        -DWITH_OPENMP=OFF -DWITH_LSR_BINDINGS=OFF -DBUILD_TESTS=OFF -DBUILD_EXAMPLES=OFF
    cmake --build build
    cmake --install build
}

# DamukoPla の AVIF のデコーダー (scripts/build-avif.ps1) と同じ指定。足さないと、clang-cl で組んだ 10 bit の AV1 が
# GCC で組んだものより最大 20% 遅い。-mtune は命令の並べ方だけを変えるので、ほかの CPU でも動く
build_dav1d() {
    meson_setup \
        "-Dc_args=-clang:-O3 -clang:-mtune=znver4 -clang:-fno-vectorize -clang:-fno-slp-vectorize -mllvm -x86-cmov-converter=false -Zl" \
        -Denable_tools=false -Denable_tests=false
    ninja -C build install
    mv "$deps/lib/libdav1d.a" "$deps/lib/dav1d.lib"
}

build_ffnvcodec() {
    make PREFIX="$deps_win" install
}

build_opus() {
    # meson は clang-cl のとき SSE4.1 の指定を付けず、組めない
    sed -i "s/\[.-msse4.1.\], \[\] \]/['-msse4.1'], ['-msse4.1'] ]/" meson.build
    grep -q "'-msse4.1'\], \['-msse4.1'\]" meson.build
    meson_setup "-Dc_args=-clang:-O3 -Zl" \
        -Dtests=disabled -Ddocs=disabled -Dextra-programs=disabled
    ninja -C build install
    mv "$deps/lib/libopus.a" "$deps/lib/opus.lib"
}

# 正式リリースの Windows 向けの組み方は古い Visual Studio のもの。添えてある設定 (configMS.h) で、エンコーダーだけを直に組む
build_lame() {
    cp configMS.h config.h
    mkdir -p "$deps/include/lame"
    cp include/lame.h "$deps/include/lame/"
    clang-cl -nologo -c -MT -Zl -clang:-O3 -DNDEBUG -DHAVE_CONFIG_H -DHAVE_XMMINTRIN_H -D_CRT_SECURE_NO_WARNINGS -w \
        -I. -Iinclude -Ilibmp3lame -Impglib libmp3lame/*.c libmp3lame/vector/xmm_quantize_sub.c
    llvm-lib -nologo -out:mp3lame.lib ./*.obj
    cp mp3lame.lib "$deps/lib/"
}

# slim/stages/svtav1.sh と同じく LTO なし、AVX-512 の経路あり (実行時に CPU を見て選ぶ)
build_svtav1() {
    cmake -S . -B build "${cmake_args[@]}" -DBUILD_TESTING=OFF -DBUILD_APPS=OFF -DENABLE_AVX512=ON -DSVT_AV1_LTO=OFF \
        "-DCMAKE_ASM_NASM_COMPILER=$(cygpath -m /ucrt64/bin/nasm.exe)"
    cmake --build build
    cmake --install build
}

for name in zlib soxr dav1d ffnvcodec opus lame svtav1; do
    echo "== ${name}"
    tarball="$(find "$sources" -maxdepth 1 -name "${name}.tar.*" | head -1)"
    test -n "$tarball"
    mkdir "$work/$name"
    # dav1d の tarball にはテスト用のシンボリックリンクがあり、Windows では作れないことがある。使わない
    tar xf "$tarball" -C "$work/$name" --strip-components=1 --exclude='*inst-check*'
    (cd "$work/$name" && "build_${name}") < /dev/null
done
# SVT-AV1 の .pc の -UEB_DLL はリンカーにも渡って止まり、-lm は MSVC に無い
sed -i 's/ -UEB_DLL//; /^Libs/s/ -lm\b//' "$deps"/lib/pkgconfig/*.pc
find "$deps" -type f | sort

echo "== ffmpeg"
# 向け先とツールチェーン。部品の選び方は FF_CONFIGURE (slim と同じもの) で、共有ライブラリの指定だけを静的に替える。
# --ar に llvm-lib を渡すと configure が引数の形を間違えるので、lib.exe で束ねる
args=(
    "--prefix=$(cygpath -m "$work/install")"
    --toolchain=msvc --cc=clang-cl --cxx=clang-cl --ld=lld-link --ar=lib.exe --nm=llvm-nm
    --arch=x86_64 --target-os=win64
    --pkg-config=pkgconf --pkg-config-flags=--static
    --optflags=-clang:-O3
    "--extra-cflags=-MT -Zl -I$deps_win/include" "--extra-cxxflags=-MT -Zl"
    "--extra-ldflags=-libpath:$deps_win/lib ${crt_link[*]}"
)
FF_CONFIGURE="${FF_CONFIGURE/--enable-shared --disable-static/--disable-shared --enable-static}"
[[ "$FF_CONFIGURE" == *"--disable-shared --enable-static"* ]]
set -f
# shellcheck disable=SC2206 # FF_CONFIGURE は空白で区切り、引用符を持たない
args+=($FF_CONFIGURE)
set +f
args+=(--disable-ffprobe --disable-ffplay --disable-doc)
# 記録用。引用が要る引数だけを引用する
command=./configure
for arg in "${args[@]}"; do
    if [[ "$arg" =~ ^[A-Za-z0-9_./=,:+@-]+$ ]]; then
        command+=" ${arg}"
    else
        command+=" $(printf '%q' "$arg")"
    fi
done
echo "$command" > "$work/configure-command.txt"

cp -r "$src" "$work/ffmpeg"
cd "$work/ffmpeg"
# 版の表示は FFmpeg が git describe で決めるが、MSYS2 に git があるとは限らない。リリースの tarball と同じく VERSION で渡す
echo "$FF_VERSION" > VERSION
./configure "${args[@]}" || { tail -60 ffbuild/config.log; exit 1; }
make -j"$(nproc)" > "$work/make.log" 2>&1 || { grep -n 'error\|Error' "$work/make.log" | head -30; exit 1; }
make install-libs install-headers > "$work/install.log" 2>&1

# DamukoPla の取り込みは版の表示がタグで始まることを確かめる
grep FFMPEG_VERSION libavutil/ffversion.h

rm -rf "$out"
mkdir -p "$out/lib"
cp -r "$work/install/include" "$out/"
for name in avcodec avfilter avformat avutil swresample swscale; do
    cp "$work/install/lib/${name}.lib" "$out/lib/"
done
for name in dav1d mp3lame opus soxr SvtAv1Enc zlib; do
    cp "$deps/lib/${name}.lib" "$out/lib/"
done

# ffmpeg コマンドの中身。DamukoPla は自分自身を変換専用に起動し、そこから ffmpeg_main を呼ぶ。
# cmdutils.h が main の置き換えを外すので、-Dmain= では変えられない。組んだあとで記号の名前を変える
echo "== fftools"
mkdir "$work/fftools"
index=0
while read -r object; do
    index=$((index + 1))
    cp "$object" "$work/fftools/$(printf '%02d' "$index")_$(basename "$object")"
done < <(find fftools -name '*.o' ! -name '*res.o' | sort) # マニフェストのリソースは本体のものを使う
main_object="$(find "$work/fftools" -name '*_ffmpeg.o')"
test -f "$main_object"
llvm-objcopy --redefine-sym main=ffmpeg_main "$main_object"
(cd "$work/fftools" && llvm-lib -nologo "-out:fftools.lib" ./*.o)
cp "$work/fftools/fftools.lib" "$out/lib/"
ls -l "$out/lib"
