#!/bin/bash
# デコードの確かめ (check-decode.sh) の見本を、Debian の ffmpeg で作る。run.sh が images.env の BUILD_IMAGE のコンテナで回す。
# Debian の ffmpeg は GPL の部品 (x264・x265 など) を含むが、見本を作るのに使うだけで、配るものには入らない。
# 引数: <見本の置き場>
#
# 形式は DamukoPla のサーバーが読むもの (media_input.cpp の kAllowedDemuxers の入れ物と、
# サムネイル・音の大きさ・変換・HLS が解く映像と音声)。1 つ 2 秒の小さなもの
set -euo pipefail
dest="$1"

apt-get update -qq
DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends ffmpeg > /dev/null
ffmpeg -hide_banner -version | head -1

cd "$dest"
video=(-f lavfi -i testsrc2=size=320x240:rate=24:duration=2)
audio=(-f lavfi -i sine=frequency=440:sample_rate=48000:duration=2)
make() {
    local name="$1"
    shift
    echo "-- ${name}"
    ffmpeg -hide_banner -nostdin -loglevel error -y "$@" "$name"
}

# 映像 (と音声)。<入れ物>-<映像>-<音声>
make mp4-h264-aac.mp4 "${video[@]}" "${audio[@]}" -c:v libx264 -pix_fmt yuv420p -c:a aac
make mkv-h264high10-flac.mkv "${video[@]}" "${audio[@]}" -c:v libx264 -pix_fmt yuv420p10le -c:a flac
make mp4-hevc-ac3.mp4 "${video[@]}" "${audio[@]}" -c:v libx265 -x265-params log-level=error -tag:v hvc1 -c:a ac3 -ac 6
make mkv-hevcmain10-eac3.mkv "${video[@]}" "${audio[@]}" -c:v libx265 -x265-params log-level=error -pix_fmt yuv420p10le -c:a eac3 -ac 6
make mkv-av1-opus.mkv "${video[@]}" "${audio[@]}" -c:v libsvtav1 -c:a libopus
make mp4-av1main10-aac.mp4 "${video[@]}" "${audio[@]}" -c:v libsvtav1 -pix_fmt yuv420p10le -c:a aac
make webm-vp9-vorbis.webm "${video[@]}" "${audio[@]}" -c:v libvpx-vp9 -c:a libvorbis
make mkv-vp9profile2-opus.mkv "${video[@]}" "${audio[@]}" -c:v libvpx-vp9 -pix_fmt yuv420p10le -c:a libopus
make ts-h264-aac.ts "${video[@]}" "${audio[@]}" -c:v libx264 -c:a aac -f mpegts
make m2ts-hevc-ac3.m2ts "${video[@]}" "${audio[@]}" -c:v libx265 -x265-params log-level=error -c:a ac3 -f mpegts -mpegts_m2ts_mode 1
make ts-mpeg2-mp2.ts "${video[@]}" "${audio[@]}" -c:v mpeg2video -c:a mp2 -f mpegts
make mpg-mpeg2-mp2.mpg "${video[@]}" "${audio[@]}" -c:v mpeg2video -c:a mp2 -f vob
make avi-mpeg4-mp3.avi "${video[@]}" "${audio[@]}" -c:v mpeg4 -c:a libmp3lame
make avi-mjpeg-pcm.avi "${video[@]}" "${audio[@]}" -c:v mjpeg -pix_fmt yuvj420p -c:a pcm_s16le
make flv-h264-aac.flv "${video[@]}" "${audio[@]}" -c:v libx264 -c:a aac
make wmv-wmv2-wmav2.wmv "${video[@]}" "${audio[@]}" -c:v wmv2 -c:a wmav2
make mov-prores-pcm.mov "${video[@]}" "${audio[@]}" -c:v prores_ks -c:a pcm_s24le
make mkv-h264-dts.mkv "${video[@]}" "${audio[@]}" -c:v libx264 -c:a dca -strict -2 -ac 2
make mkv-h264-truehd.mkv "${video[@]}" "${audio[@]}" -c:v libx264 -c:a truehd -strict -2
make raw-h264.h264 "${video[@]}" -c:v libx264 -f h264
make raw-hevc.hevc "${video[@]}" -c:v libx265 -x265-params log-level=error -f hevc
make raw-mpeg4.m4v "${video[@]}" -c:v mpeg4 -f m4v

# 音楽
make audio-mp3.mp3 "${audio[@]}" -c:a libmp3lame
make audio-flac.flac "${audio[@]}" -c:a flac
make audio-wav.wav "${audio[@]}" -c:a pcm_s16le
make audio-adts.aac "${audio[@]}" -c:a aac -f adts
make audio-aac.m4a "${audio[@]}" -c:a aac
make audio-alac.m4a "${audio[@]}" -c:a alac
make audio-vorbis.ogg "${audio[@]}" -c:a libvorbis
make audio-opus.opus "${audio[@]}" -c:a libopus
make audio-wma.wma "${audio[@]}" -c:a wmav2

ls -l "$dest"
