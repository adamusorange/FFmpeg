#!/bin/bash
# 組んだものを素の Debian 13 (images.env の RUNTIME_IMAGE。DamukoPla のサーバーのベースと同じ slim) の /usr/local に置き、
# 動くことを確かめる。run.sh がそのコンテナの中で root で回す。
# 引数: <make install の中身 (root。下に usr/local がある)>
# 環境変数: EXPECT_NVIDIA=1 なら NVENC と NVDEC (-hwaccel cuda) も確かめる (run.sh の GPU=wsl)
#
# - ldd: どれも読めて、読むのは /usr/local/lib の 7 本と、ベースの OS の glibc (パッケージ libc6) だけ
# - ffmpeg -version・-buildconf に GPL も nonfree も無く、ライセンスが LGPL 3
# - DamukoPla のサーバーが ffmpeg に渡す引数の形 (エンコーダーの試し、HLS の区切り、変換) が通る。
#   NVENC は GPU が要るので、映像のエンコーダーは mpeg4 に替えて回す。
#   AV1 (CPU) の変換は SVT-AV1 で 10 bit (preset 6・CRF 40) の AV1 を作り、mkv・mp4・webm に入れて解けることを見る
set -euo pipefail
root="$(realpath "$1")"
fail=0

error() {
    echo "::error::$*"
    fail=1
}

cp -a "$root/usr/local/." /usr/local/
ldconfig
ffmpeg=/usr/local/bin/ffmpeg

# パッケージの名前。/lib と /usr/lib は同じ (merged-usr) だが、dpkg はどちらか一方で覚えている
owner() {
    local f="$1" r c p
    r="$(readlink -f "$f")"
    for c in "$f" "$r" "/usr$f" "/usr$r" "${f#/usr}" "${r#/usr}"; do
        p="$(dpkg -S "$c" 2>/dev/null | grep -v '^diversion ' | head -n 1 | cut -d: -f1)" || true
        if [[ -n "$p" ]]; then
            echo "$p"
            return
        fi
    done
    echo "unknown"
}

echo "== ldd"
for f in $(find /usr/local/lib -maxdepth 1 -type f -name 'lib*.so.*' | sort) "$ffmpeg"; do
    deps="$(ldd "$f")"
    echo "$f"
    sed 's/^/    /' <<< "$deps"
    if grep -q 'not found' <<< "$deps"; then
        error "$(basename "$f"): 読めない部品があります"
    fi
    for p in $(awk '$2 == "=>" { print $3; next } $1 ~ /^\// { print $1 }' <<< "$deps"); do
        case "$p" in
            /usr/local/lib/libav*.so.* | /usr/local/lib/libsw*.so.*) continue ;;
        esac
        o="$(owner "$p")"
        [[ "$o" == libc6 ]] || error "$(basename "$f"): glibc でない部品 ${p} (${o}) を読みます"
    done
done

echo "== version"
"$ffmpeg" -hide_banner -version | tee /tmp/version.txt
"$ffmpeg" -hide_banner -buildconf | tee /tmp/buildconf.txt
"$ffmpeg" -hide_banner -L | tee /tmp/license.txt
if grep -Eq -- '--enable-(gpl|nonfree)' /tmp/version.txt /tmp/buildconf.txt; then
    error "GPL か nonfree の構成で組まれています"
fi
grep -q -- '--enable-version3' /tmp/buildconf.txt || error "--enable-version3 で組まれていません"
grep -q 'GNU Lesser General Public' /tmp/license.txt || error "ライセンスが LGPL ではありません"
grep -q 'version 3 of the License' /tmp/license.txt || error "ライセンスが LGPL 3 ではありません"
grep -q '^ffmpeg version n' /tmp/version.txt || error "版の表示がタグで始まっていません"

# 引数の並びと、出力が解けること
ff() {
    "$ffmpeg" -hide_banner -nostdin "$@"
}
decodes() {
    if ! ff -loglevel warning -i "$1" -f null - 2> /tmp/decode.txt || [[ -s /tmp/decode.txt ]]; then
        cat /tmp/decode.txt
        error "$1 を警告なしに解けません"
    fi
}
step() {
    echo "-- $*"
}

echo "== server"
cd "$(mktemp -d)"

# conversion_job.cpp の TryEncoder (起動時にエンコーダーを試す)
try_encoder() {
    local kind="$1" encoder="$2" args
    if [[ "$kind" == video ]]; then
        args=(-f lavfi -i color=size=256x256:rate=10:duration=0.5 -frames:v 3 -c:v "$encoder")
    else
        args=(-f lavfi -i sine=frequency=440:duration=0.5 -c:a "$encoder")
    fi
    ff -loglevel error "${args[@]}" -f null -
}
for encoder in libopus libmp3lame flac; do
    step "TryEncoder ${encoder}"
    try_encoder audio "$encoder" || error "${encoder} を試せません"
done
for encoder in mpeg4 libsvtav1; do
    step "TryEncoder ${encoder}"
    try_encoder video "$encoder" || error "${encoder} を試せません"
done

# サーバーの単体テストの見本の作り方 (transcode_test.cpp の MakeVideo。映像 mpeg4、音声 aac)
step "MakeVideo"
ff -loglevel error -y -f lavfi -i testsrc2=size=320x240:rate=25:duration=6 \
    -f lavfi -i sine=frequency=440:sample_rate=48000:duration=6 \
    -c:v mpeg4 -g 50 -c:a aac -f mpegts in.ts || error "mpegts の見本を作れません"
ff -loglevel error -y -f lavfi -i testsrc2=size=320x240:rate=25:duration=6 \
    -f lavfi -i sine=frequency=440:sample_rate=48000:duration=6 \
    -c:v mpeg4 -c:a ac3 -ac 6 -f matroska in.mkv || error "5.1 の AC-3 の見本を作れません"
ff -loglevel error -y -f lavfi -i sine=frequency=440:sample_rate=44100:duration=3 \
    -c:a pcm_s16le -f matroska pcm.mkv || error "PCM の見本を作れません"
decodes in.ts
decodes in.mkv

# hls_plan.cpp の BuildTranscodeArguments (fd で受け、断片の mp4 を pipe に出す)。音声はそのまま写す形と、Opus に作り直す形
hls() {
    local input="$1" format="$2"
    shift 2
    ff -nostats -loglevel error -copyts "${pre[@]}" -protocol_whitelist fd -f "$format" -fd 3 -i fd: \
        -map 0:V:0 -map 0:a:0 -c:v mpeg4 -vf 'scale=-2:min(ih\,180)' -force_key_frames 0.000000,4.000000 \
        "$@" -copypriorss 0 -f mp4 -movflags +empty_moov+delay_moov+frag_keyframe+default_base_moof \
        -frag_interleave 1 -use_editlist 1 pipe:1 3< "$input"
}
step "HLS (音声を写す)"
pre=()
hls in.ts mpegts -c:a copy -bsf:a aac_adtstoasc > hls-copy.mp4 || error "HLS の区切り (音声を写す) を作れません"
decodes hls-copy.mp4
step "HLS (5.1 を 2 チャンネルの Opus に作り直す)"
pre=(-downmix stereo)
hls in.mkv matroska -af aresample=out_chlayout=stereo:rematrix_maxval=1 -c:a libopus -b:a 128k -ac 2 \
    > hls-opus.mp4 || error "HLS の区切り (Opus) を作れません"
decodes hls-opus.mp4

# conversion.cpp の BuildFfmpegArguments (fd で受け、進み具合を pipe に出す)
convert() {
    local input="$1" format="$2"
    shift 2
    ff -nostats -loglevel info -progress pipe:1 -n -protocol_whitelist fd -f "$format" -fd 3 -i fd: "$@" \
        3< "$input" > progress.txt 2> convert.txt || return 1
    grep -q '^progress=end$' progress.txt
}
step "変換 (動画を mkv に)"
# 2 チャンネルの見本で回す。5.1(side) (AC-3 の 5.1 の多く) は、libopus の口が mapping_family の指定なしでは受けない
# (上流の動き。Debian の ffmpeg 7.1 でも同じ)
convert in.ts mpegts -map 0:V:0 -map 0:a? -map 0:s? -map 0:t? -map_metadata 0 -map_chapters 0 \
    -c:v mpeg4 -vf 'scale=-2:min(ih\,180)' -c:a libopus -b:a 128k -vbr on -compression_level 10 -application audio \
    -c:s copy -c:t copy -f matroska out.mkv || { cat convert.txt; error "動画を mkv に変換できません"; }
decodes out.mkv
step "変換 (動画を mp4 に)"
convert in.ts mpegts -map 0:V:0 -map 0:a? -map_metadata 0 -map_chapters 0 -c:v mpeg4 -c:a copy \
    -movflags +faststart -f mp4 out.mp4 || { cat convert.txt; error "動画を mp4 に変換できません"; }
decodes out.mp4
# AV1 (CPU) の変換 (DamukoPla#450)。SVT-AV1 で 10 bit の AV1 を作り、音声は Opus にする。入れ物ごとに作って、
# 映像が AV1・yuv420p10le で、頭から終わりまで解けることを見る (解くのは dav1d)
for container in matroska:mkv mp4:mp4 webm:webm; do
    format="${container%%:*}"
    file="out-av1.${container##*:}"
    step "変換 (AV1 10 bit を ${format} に)"
    convert in.ts mpegts -map 0:V:0 -map 0:a? -map_metadata 0 \
        -c:v libsvtav1 -preset 6 -crf 40 -pix_fmt yuv420p10le -vf 'scale=-2:min(ih\,180)' \
        -c:a libopus -b:a 160k -vbr on -compression_level 10 -application audio \
        -f "$format" "$file" || { cat convert.txt; error "AV1 10 bit を ${format} に変換できません"; continue; }
    # ffprobe は組まないので、ffmpeg が入力を読んだときの要約で見る (出力を指定しないので終わりの状態は失敗になる)
    info="$(ff -i "$file" 2>&1 || true)"
    grep -Eq 'Stream #0:0.*: Video: av1 .*yuv420p10le' <<< "$info" \
        || { echo "$info"; error "${file} の映像が AV1 の 10 bit ではありません"; }
    grep -Eq 'Stream #0:1.*: Audio: opus' <<< "$info" || { echo "$info"; error "${file} の音声が Opus ではありません"; }
    decodes "$file"
done
step "変換 (音楽を MP3 に)"
convert pcm.mkv matroska -map 0:a:0 -map 0:v? -c:v copy -map_metadata 0 \
    -c:a libmp3lame -b:a 320k -id3v2_version 3 -f mp3 out.mp3 || { cat convert.txt; error "MP3 に変換できません"; }
decodes out.mp3
step "変換 (音楽を FLAC に)"
convert pcm.mkv matroska -map 0:a:0 -map 0:v? -c:v copy -map_metadata 0 \
    -c:a flac -compression_level 8 -f flac out.flac || { cat convert.txt; error "FLAC に変換できません"; }
decodes out.flac
step "変換 (音楽をカバー付きの Opus に)"
# media_tags.cpp が作る ffmetadata の形。値は FLAC の PICTURE のブロック (表紙・image/png・1x1) を base64 にしたもの
be32() {
    printf "$(printf '\\x%02x\\x%02x\\x%02x\\x%02x' $(($1 >> 24 & 255)) $(($1 >> 16 & 255)) $(($1 >> 8 & 255)) $(($1 & 255)))"
}
base64 -d > cover.png <<< 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=='
picture="$({ be32 3; be32 9; printf 'image/png'; be32 0; be32 1; be32 1; be32 32; be32 0
    be32 "$(stat -c %s cover.png)"; cat cover.png; } | base64 -w0)"
printf ';FFMETADATA1\nMETADATA_BLOCK_PICTURE=%s\n' "$picture" > cover.txt
convert pcm.mkv matroska -f ffmetadata -i cover.txt -map 0:a:0 -map_metadata 0 -map_metadata:s:a:0 1:g \
    -c:a libopus -b:a 160k -vbr on -compression_level 10 -application audio -f opus out.opus \
    || { cat convert.txt; error "Opus に変換できません"; }
decodes out.opus

if [[ "${EXPECT_NVIDIA:-}" == 1 ]]; then
    echo "== nvidia"
    for encoder in h264_nvenc hevc_nvenc av1_nvenc; do
        step "TryEncoder ${encoder}"
        # AV1 の NVENC は Ada 以降の GPU だけが持つ。持たない GPU では止めない
        if ! try_encoder video "$encoder"; then
            [[ "$encoder" == av1_nvenc ]] && echo "::warning::av1_nvenc は使えません (GPU が持たない場合があります)" \
                || error "${encoder} を試せません"
        fi
    done
    step "HLS (hevc_nvenc)"
    pre=(-hwaccel cuda)
    ff -nostats -loglevel error -y -f lavfi -i testsrc2=size=1280x720:rate=30:duration=4 -c:v h264_nvenc -f mp4 nv.mp4 \
        || error "h264_nvenc で見本を作れません"
    ff -nostats -loglevel error -hwaccel cuda -copyts -protocol_whitelist fd -f mp4 -fd 3 -i fd: -map 0:V:0 \
        -c:v hevc_nvenc -preset p4 -tune hq -rc vbr -b:v 4000000 -maxrate 6000000 -bufsize 8000000 -bf 0 \
        -forced-idr 1 -no-scenecut 1 -g 9999 -tag:v hvc1 -vf 'scale=-2:min(ih\,720)' -force_key_frames 0,2 \
        -f mp4 -movflags +empty_moov+delay_moov+frag_keyframe+default_base_moof pipe:1 3< nv.mp4 > nv-hls.mp4 \
        || error "-hwaccel cuda と hevc_nvenc で HLS の区切りを作れません"
    decodes nv-hls.mp4
    step "NVDEC (-hwaccel cuda で GPU のまま解く)"
    ff -loglevel error -hwaccel cuda -hwaccel_output_format cuda -i nv-hls.mp4 -f null - \
        || error "-hwaccel cuda で解けません"
fi

exit "$fail"
