#!/bin/bash
# linux-slim の configure の要約が、決めた構成になっているかを確かめる (slim/check-configure.sh の Linux 版)。
# 引数: build.sh の出力 (configure が出す要約を含む)
#
# 要らないものが入っていないことは一覧を丸ごと比べる。要るものが外れていないことは、
# --fatal-warnings (要求したものが外れると警告が出る) と、ここの両方で見る。
set -euo pipefail
log="$1"
fail=0

# 見出しの次の行から空行までを、1 語ずつ並べる
section() {
    awk -v h="$1" '
        $0 == h { on = 1; next }
        on && /^[[:space:]]*$/ { exit }
        on { for (i = 1; i <= NF; i++) print $i }
    ' "$log" | sort
}

# 見出しの一覧が、期待する語 (空白区切り) とちょうど同じであること
expect_exactly() {
    local actual expected
    actual="$(section "$1" | xargs)"
    expected="$(tr ' ' '\n' <<< "$2" | sed '/^$/d' | sort | xargs)"
    if [[ "$actual" != "$expected" ]]; then
        echo "::error::$1 が想定と違います: [$actual] (想定 [$expected])"
        fail=1
    fi
}

# 要約の 1 行 (項目と値) があること
expect_line() {
    if ! grep -Eq "^$1 +$2\$" "$log"; then
        echo "::error::$1 が $2 ではありません"
        fail=1
    fi
}

if ! grep -q '^External libraries:$' "$log"; then
    echo "::error::configure の要約が出力にありません"
    exit 1
fi

# iconv は glibc のもの。configure は --disable-autodetect でも libc の iconv を探す (字幕の文字コードの変換に使う)
expect_exactly 'External libraries:' 'iconv libdav1d libmp3lame libopus libsoxr libsvtav1 zlib'
# cuda は NVENC・NVDEC が引き込む、実行時に読み込む CUDA の口 (SDK は要らない)
expect_exactly 'External libraries providing hardware acceleration:' 'cuda ffnvcodec nvdec nvenc'
expect_exactly 'Libraries:' 'avcodec avdevice avfilter avformat avutil swresample swscale'
expect_exactly 'Programs:' 'ffmpeg'
expect_exactly 'Enabled hwaccels:' '
    av1_nvdec h264_nvdec hevc_nvdec mjpeg_nvdec mpeg1_nvdec mpeg2_nvdec mpeg4_nvdec
    vc1_nvdec vp8_nvdec vp9_nvdec wmv3_nvdec'
expect_exactly 'Enabled protocols:' 'fd file pipe'
expect_exactly 'Enabled indevs:' 'lavfi'
expect_exactly 'Enabled outdevs:' ''
# ffmpeg のコマンドが引き込むもの (anull・atrim・crop・hflip・null・rotate・transpose・trim・vflip) を含む
expect_exactly 'Enabled filters:' '
    aformat anull aresample atempo atrim color crop dynaudnorm format hflip null rotate scale sine testsrc2
    transpose trim vflip'
# mpeg4 は h263 を引き込む
expect_exactly 'Enabled encoders:' '
    aac ac3 av1_nvenc flac h263 h264_nvenc hevc_nvenc libmp3lame libopus libsvtav1 mpeg4 pcm_s16le wrapped_avframe'
# mp4 は mov を、mpegts は adts・latm を引き込む
expect_exactly 'Enabled muxers:' 'adts flac latm matroska mov mp3 mp4 mpegts null ogg opus webm'

expect_line 'threading support' 'pthreads'
expect_line 'network support' 'no'
expect_line 'debug symbols' 'no'
expect_line 'strip symbols' 'yes'
if ! grep -qx 'License: LGPL version 3 or later' "$log"; then
    echo "::error::ライセンスが LGPL 3 ではありません"
    fail=1
fi

exit "$fail"
