#!/bin/bash
# 組んだ静的ライブラリが、DamukoPla の本体へ繋げるものかを確かめる。MSYS2 の bash で回す (run.ps1 が呼ぶ)。
# 引数: <出力の置き場 (build.sh の出力)> <作業の置き場>
# 環境変数: LLVM_BIN
#
# - 13 本だけで、どれも x86-64 の COFF
# - C ランタイムの指定 (/DEFAULTLIB、/FAILIFMISMATCH) を持たない (Release と Debug の両方へ繋ぐため)。
#   Windows SDK の GUID の置き場 (uuid.lib) だけは、C ランタイムに関わらないので許す
# - 静的な C ランタイム (libcmt・libcmtd のどちらでも) と OS の DLL だけで exe にでき、C ランタイムの DLL を引かない
# - その exe で、要るエンコーダーと書き出しがあり、変換 (AV1・Opus・MP3・FLAC) が頭から終わりまで回る
set -euo pipefail
out="$(realpath "$(cygpath -u "$1")")"
work="$(realpath "$(cygpath -u "$2")")"
: "${LLVM_BIN:?}"
export PATH="$(cygpath -u "$LLVM_BIN"):/usr/bin:/bin"
export MSYS2_ARG_CONV_EXCL='*'
here="$(cd "$(dirname "$0")" && pwd)"
fail=0

error() {
    echo "::error::$*"
    fail=1
}

libs="avcodec avfilter avformat avutil swresample swscale dav1d mp3lame opus soxr SvtAv1Enc zlib fftools"
expected="$(for l in $libs; do echo "${l}.lib"; done | sort | xargs)"
actual="$(find "$out/lib" -mindepth 1 -maxdepth 1 -printf '%f\n' | sort | xargs)"
[[ "$actual" == "$expected" ]] || error "lib の中身が想定と違います: [${actual}] (想定 [${expected}])"

for l in $libs; do
    file="$(cygpath -m "$out/lib/${l}.lib")"
    formats="$(llvm-readobj --file-headers "$file" | sed -n 's/^Format: *//p' | sort -u | xargs)"
    [[ "$formats" == COFF-x86-64 ]] || error "${l}.lib: x86-64 の COFF だけではありません (${formats})"
    directives="$(llvm-readobj --coff-directives "$file" | tr ' ' '\n' | tr -d '"' \
        | grep -iE '^/(defaultlib|failifmismatch)' | grep -viE '^/defaultlib:uuid(\.lib)?$' | sort -u | xargs || true)"
    [[ -z "$directives" ]] || error "${l}.lib: C ランタイムの指定があります: ${directives}"
done

# FFmpeg が使う OS の DLL は、configure の調べたものをここに並べる。増えたら DamukoPla の CMake も直す
system_libs="ole32.lib user32.lib bcrypt.lib psapi.lib shell32.lib advapi32.lib"
test_dir="$work/check"
rm -rf "$test_dir"
mkdir -p "$test_dir"
cd "$test_dir"
all_libs="$(for l in fftools avfilter avformat avcodec swscale swresample avutil dav1d mp3lame opus SvtAv1Enc soxr zlib; do echo "${l}.lib"; done | xargs)"
for crt in MT MTd; do
    # shellcheck disable=SC2086
    clang-cl -nologo "-$crt" "$(cygpath -m "$here/cli-test.c")" "-Fe:cli-$crt.exe" "-Fo:cli-$crt.obj" \
        -link "-libpath:$(cygpath -m "$out/lib")" $all_libs $system_libs oldnames.lib
    dlls="$(llvm-readobj --coff-imports "cli-$crt.exe" | sed -n 's/^  Name: *//p' | tr 'A-Z' 'a-z' | sort -u | xargs)"
    echo "cli-$crt.exe: ${dlls}"
    if grep -qE 'ucrtbase|vcruntime|msvc|api-ms-win-crt' <<< "$dlls"; then
        error "cli-$crt.exe: C ランタイムの DLL を引いています (${dlls})"
    fi
done

ff=(./cli-MT.exe -hide_banner -nostdin -loglevel error -y)
encoders="$(./cli-MT.exe -hide_banner -encoders | awk '{ print $2 }' | tr -d '\r')"
for name in libsvtav1 h264_nvenc hevc_nvenc av1_nvenc libopus libmp3lame flac mpeg4; do
    grep -qx "$name" <<< "$encoders" || error "エンコーダー ${name} がありません"
done
muxers="$(./cli-MT.exe -hide_banner -muxers | awk '$1 == "E" { print $2 }' | tr ',' '\n' | tr -d '\r')"
for name in mp4 matroska webm ogg opus mp3 flac; do
    grep -qx "$name" <<< "$muxers" || error "書き出し ${name} がありません"
done
./cli-MT.exe -hide_banner -version | tee version.txt
! grep -qE -- '--enable-(gpl|nonfree)( |$)' version.txt || error "LGPL の構成ではありません"

# 入力の見本は、素の値から作る (lavfi は持たない)
head -c $((320 * 240 * 3 / 2 * 24)) /dev/urandom > video.yuv
head -c $((48000 * 2 * 2 * 2)) /dev/urandom > audio.pcm
video=(-f rawvideo -pix_fmt yuv420p -video_size 320x240 -framerate 24 -i video.yuv)
audio=(-f s16le -ar 48000 -ch_layout stereo -i audio.pcm)
"${ff[@]}" "${video[@]}" "${audio[@]}" -c:v libsvtav1 -preset 6 -crf 40 -pix_fmt yuv420p10le -c:a libopus av1.mkv
"${ff[@]}" "${audio[@]}" -c:a libmp3lame audio.mp3
"${ff[@]}" "${audio[@]}" -c:a flac -af aresample=96000:resampler=soxr audio.flac
# 解けることは、別の形式へもう一度変換して見る (null の書き出しは持たない)
"${ff[@]}" -xerror -i av1.mkv -c:v mpeg4 -c:a flac -frames:v 24 decoded.mkv
"${ff[@]}" -xerror -i audio.mp3 -c:a flac mp3.flac
"${ff[@]}" -xerror -i audio.flac -c:a libopus flac.opus
ls -l ./*.mkv ./*.mp3 ./*.flac ./*.opus

exit "$fail"
