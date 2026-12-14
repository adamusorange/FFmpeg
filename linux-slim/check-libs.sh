#!/bin/bash
# 組んだ .so と ffmpeg が、配れる形かを確かめる。run.sh がビルド用イメージのコンテナの中で root で回す。
# 引数: <make install の中身 (root。下に usr/local がある)>
#
# - lib は 7 本の lib<名前>.so.<版> と、その別名 (lib<名前>.so.<大きい版>・lib<名前>.so) だけ
# - SONAME は lib<名前>.so.<大きい版>
# - NEEDED は 7 本どうしと glibc だけ (依存は静的に抱える)。RPATH・RUNPATH を持たない
# - テキストの再配置 (TEXTREL) が無い。記号 (.symtab) とデバッグ情報が落ちている
# - 抱えた依存 (dav1d・soxr・Opus・LAME・SVT-AV1・zlib) の記号を外に見せない (使う側の同じ名前の記号と取り違えない)
# - .pc で、サーバーと同じく pkg-config からリンクして動かせる (link-test.c)
set -euo pipefail
root="$(realpath "$1")"
prefix=/usr/local
lib="$root$prefix/lib"
fail=0

error() {
    echo "::error::$*"
    fail=1
}

libs="avcodec avdevice avfilter avformat avutil swresample swscale"
# glibc が持つもの。Debian 13 の glibc は libpthread・libdl・librt を libc に統合しているが、名前は残っている
allowed_glibc=" libc.so.6 libm.so.6 libmvec.so.1 libdl.so.2 libpthread.so.0 librt.so.1 ld-linux-x86-64.so.2 "
ours=" "
for l in $libs; do
    real="$(find "$lib" -maxdepth 1 -type f -name "lib${l}.so.*" -printf '%f\n')"
    if [[ "$(wc -w <<< "$real")" -ne 1 ]]; then
        error "lib${l}.so の実体がちょうど 1 つではありません: [${real}]"
        continue
    fi
    major="$(sed -E "s/^lib${l}\.so\.([0-9]+)\..*/\1/" <<< "$real")"
    [[ "$(readlink "$lib/lib${l}.so.${major}")" == "$real" ]] || error "lib${l}.so.${major} が ${real} を指していません"
    [[ "$(readlink "$lib/lib${l}.so")" == "lib${l}.so.${major}" || "$(readlink "$lib/lib${l}.so")" == "$real" ]] \
        || error "lib${l}.so が ${real} を指していません"
    ours+="lib${l}.so.${major} "
done

expected_entries="$(for l in $libs; do find "$lib" -maxdepth 1 -name "lib${l}.so*" -printf '%f\n'; done | sort | xargs) pkgconfig"
actual_entries="$(find "$lib" -mindepth 1 -maxdepth 1 -printf '%f\n' | sort | xargs)"
[[ "$actual_entries" == "$expected_entries" ]] || error "lib に想定しないものがあります: [${actual_entries}]"
actual_bin="$(find "$root$prefix/bin" -mindepth 1 -maxdepth 1 -printf '%f\n' | sort | xargs)"
[[ "$actual_bin" == ffmpeg ]] || error "bin の中身が ffmpeg だけではありません: [${actual_bin}]"

check_elf() {
    local f="$1" name dynamic needed n
    name="$(basename "$f")"
    dynamic="$(readelf -dW "$f")"

    machine="$(readelf -hW "$f" | sed -n 's/^ *Machine: *//p')"
    [[ "$machine" == "Advanced Micro Devices X86-64" ]] || error "${name}: x86-64 ではありません (${machine})"

    needed="$(sed -n 's/.*(NEEDED) *Shared library: \[\(.*\)\]$/\1/p' <<< "$dynamic" | xargs)"
    for n in $needed; do
        [[ "$allowed_glibc$ours" == *" $n "* ]] || error "${name}: 想定しない NEEDED ${n} があります"
    done
    if grep -Eq '\((RPATH|RUNPATH)\)' <<< "$dynamic"; then
        error "${name}: RPATH か RUNPATH があります"
    fi
    if grep -q '(TEXTREL)' <<< "$dynamic" || grep -Eq '\(FLAGS\).*TEXTREL' <<< "$dynamic"; then
        error "${name}: テキストの再配置 (TEXTREL) があります"
    fi
    if readelf -SW "$f" | grep -Eq ' \.(symtab|debug_[a-z_]+) '; then
        error "${name}: 記号かデバッグ情報が残っています"
    fi
    printf '%-26s %10d bytes  NEEDED %s\n' "$name" "$(stat -c %s "$f")" "$needed"
}

for l in $libs; do
    so="$(find "$lib" -maxdepth 1 -type f -name "lib${l}.so.*" | head -1)"
    [[ -n "$so" ]] || continue
    check_elf "$so"
    soname="$(readelf -dW "$so" | sed -n 's/.*(SONAME) *Library soname: \[\(.*\)\]$/\1/p')"
    [[ "$ours" == *" ${soname} "* && "$soname" == "lib${l}.so."* ]] || error "$(basename "$so"): SONAME が ${soname:-(なし)} です"
    # 抱えた依存の記号。FFmpeg の版の台本 (lib*.v) が av*・sw* だけを見せる
    leaked="$(nm -D --defined-only "$so" | awk '{ print $NF }' \
        | { grep -E '^(dav1d_|soxr_|opus_|lame_|hip_|id3tag_|svt_|Svt|inflate|deflate|crc32|adler32|zlib|compress|uncompress)' || true; } \
        | head -5 | xargs)"
    [[ -z "$leaked" ]] || error "$(basename "$so"): 抱えた依存の記号を見せています: ${leaked}"
done
check_elf "$root$prefix/bin/ffmpeg"

# サーバーと同じく pkg-config で見つけてリンクし、動かす。/usr/local に置く形で確かめる
cp -a "$root$prefix/." "$prefix/"
ldconfig
modules="libavformat libavcodec libavutil libswscale libswresample libavfilter libavdevice"
for m in $modules; do
    printf '%-14s %s\n' "$m" "$(pkg-config --modversion "$m")"
done
# shellcheck disable=SC2046 # pkg-config の出力は語に分ける
gcc -std=c11 -Wall -Werror -o /tmp/link-test "$(dirname "${BASH_SOURCE[0]}")/link-test.c" $(pkg-config --cflags --libs $modules)
/tmp/link-test || error "link-test が失敗しました"

exit "$fail"
