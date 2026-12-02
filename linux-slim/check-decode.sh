#!/bin/bash
# make-samples.sh の見本を、組んだ ffmpeg で頭から終わりまで解く。run.sh が images.env の RUNTIME_IMAGE のコンテナで回す。
# 引数: <make install の中身 (root。下に usr/local がある)> <見本の置き場>
#
# 見本ごとに、映像と音声のどのストリームも、解いたコマが 1 つ以上あり、解けなかったコマが無いことを見る
set -euo pipefail
root="$(realpath "$1")"
samples="$(realpath "$2")"
fail=0

error() {
    echo "::error::$*"
    fail=1
}

cp -a "$root/usr/local/." /usr/local/
ldconfig

count=0
for f in "$samples"/*; do
    name="$(basename "$f")"
    # verbose で、終わりにストリームごとの解いたコマの数が出る
    if ! /usr/local/bin/ffmpeg -hide_banner -nostdin -loglevel verbose -i "$f" -map 0:v? -map 0:a? -f null - \
        > /dev/null 2> /tmp/decode.txt; then
        grep -Ei 'error|invalid|not' /tmp/decode.txt | head -5
        error "${name}: 解けません"
        continue
    fi
    # 例: Input stream #0:0 (video): 48 packets read (12345 bytes); 48 frames decoded; 0 decode errors;
    streams="$(grep -E 'Input stream #0:[0-9]+ \((video|audio)\):' /tmp/decode.txt || true)"
    if [[ -z "$streams" ]]; then
        error "${name}: 解いたストリームがありません"
        continue
    fi
    while read -r line; do
        frames="$(sed -nE 's/.* ([0-9]+) (frames|samples) decoded.*/\1/p' <<< "$line" | head -1)"
        errors="$(sed -nE 's/.* ([0-9]+) decode errors.*/\1/p' <<< "$line")"
        if [[ -z "$frames" || "$frames" -eq 0 || "${errors:-0}" -ne 0 ]]; then
            error "${name}: ${line}"
        fi
    done <<< "$streams"
    # どのデコーダーで解いたか (例: h264 (native)、av1 (libdav1d))
    codecs="$(sed -nE 's/^ *Stream #0:[0-9]+ -> #0:[0-9]+ \(([^ ]+ \([^)]+\)) -> .*/\1/p' /tmp/decode.txt | xargs)"
    printf '%-28s %s\n' "$name" "$codecs"
    count=$((count + 1))
done
echo "${count} 個の見本を解きました"
[[ "$count" -gt 0 ]] || error "見本がありません"

exit "$fail"
