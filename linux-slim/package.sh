#!/bin/bash
# 組んだものを tar.xz にまとめ、組の記録の .json を書く。run.sh がビルド用イメージのコンテナの中で回す。
# .json の形は build-android.yml の記録にそろえる (ビルド用イメージは BtbN でなく Debian で、確かめたイメージも書く)。
#
# 引数: <FFmpeg のソース> <slim/sources.txt> <出力の置き場 (root・configure-command.txt・tools.json がある)>
# 環境変数: LINUX_DEPS・BUILD_IMAGE・RUNTIME_IMAGE・WORKFLOW_COMMIT (必須)、REVISION・WORKFLOW_RUN・SOURCE_REPOSITORY (任意)
# 出力: <出力>/artifacts/<資産名>.tar.xz と .json、<出力>/artifacts/asset.txt (資産名)
#
# アーカイブの中身は <資産名>/ の下に bin/ffmpeg、lib/ (.so 7 本とその別名、pkgconfig/)、include/、LICENSE.txt (LGPL 3)。
# .pc の prefix は /usr/local なので、/usr/local に置けば pkg-config でそのまま使える。
# .so に静的に抱えた依存 (slim/sources.txt) の許諾文は、slim・Android と同じく取り込む側 (DamukoPla) が添える
set -euo pipefail
src="$(realpath "$1")"
sources_txt="$(realpath "$2")"
out="$(realpath "$3")"
: "${LINUX_DEPS:?}" "${BUILD_IMAGE:?}" "${RUNTIME_IMAGE:?}" "${WORKFLOW_COMMIT:?}"
REVISION="${REVISION:-}"
WORKFLOW_RUN="${WORKFLOW_RUN:-}"
prefix=/usr/local
config=slim
target=linux64
variant=lgpl-shared

git config --global --add safe.directory '*'
source_tag="$(git -C "$src" describe --tags --exact-match)"
source_commit="$(git -C "$src" rev-parse HEAD)"
source_repository="${SOURCE_REPOSITORY:-$(git -C "$src" remote get-url origin | sed 's/\.git$//')}"
# BtbN の ADDIN と同じ、FFmpeg の版の上 2 桁 (n9.0.1-... なら 9.0)
if [[ ! "$source_tag" =~ ^n([0-9]+\.[0-9]+) ]]; then
    echo "::error::タグが n<版> で始まっていません: ${source_tag}"
    exit 1
fi
addin="${BASH_REMATCH[1]}"

# DamukoPla の取り込みは版の表示がタグで始まることを確かめる
if ! grep -Fq "#define FFMPEG_VERSION \"${source_tag}\"" "$out/root$prefix/include/libavutil/ffversion.h"; then
    echo "::error::版の表示がタグと違います"
    grep FFMPEG_VERSION "$out/root$prefix/include/libavutil/ffversion.h"
    exit 1
fi

asset="ffmpeg-${source_tag}-${target}-${variant}-${addin}-${config}"
# 同じタグを構成を変えて組み直したもの。資産は上書きしないので名前を変える
[[ -z "$REVISION" ]] || asset="${asset}-r${REVISION}"
artifacts="$out/artifacts"
rm -rf "$artifacts"
mkdir -p "$artifacts"
# まとめるのはコンテナの中で。手元では出力が Windows のフォルダにあり、権限が落ちる
stage="/tmp/stage"
rm -rf "$stage"
mkdir -p "$stage/$asset"
cp -a "$out/root$prefix/bin" "$out/root$prefix/lib" "$out/root$prefix/include" "$stage/$asset/"
# --enable-version3 なので LGPL 3
cp "$src/COPYING.LGPLv3" "$stage/$asset/LICENSE.txt"
# 権限は make install と同じ形 (実行するものとライブラリの実体は 755、ほかは 644) にそろえる
find "$stage" -type d -exec chmod 755 {} +
find "$stage" -type f -exec chmod 644 {} +
chmod 755 "$stage/$asset/bin/ffmpeg"
find "$stage/$asset/lib" -maxdepth 1 -type f -name 'lib*.so.*' -exec chmod 755 {} +
mtime="$(git -C "$src" log -1 --format=%ct)"
tar -C "$stage" --sort=name --owner=0 --group=0 --numeric-owner --mtime="@${mtime}" \
    -cJf "$artifacts/${asset}.tar.xz" "$asset"
sha256="$(sha256sum "$artifacts/${asset}.tar.xz" | cut -d' ' -f1)"

# ファイルごとの大きさと SHA-256 (別名のリンクは除く)
describe_files() {
    for f in "$@"; do
        jq -n --arg name "$(basename "$f")" --argjson size "$(stat -c %s "$f")" \
            --arg sha256 "$(sha256sum "$f" | cut -d' ' -f1)" '$ARGS.named'
    done | jq -s .
}
mapfile -t so_files < <(find "$stage/$asset/lib" -maxdepth 1 -type f -name 'lib*.so.*' | sort)
libraries="$(describe_files "${so_files[@]}")"
programs="$(describe_files "$stage/$asset/bin/ffmpeg")"
dependencies="$(jq -Rn --arg deps "$LINUX_DEPS" '($deps | split(" ")) as $names
    | [inputs | select(test("^\\s*(#|$)") | not) | [splits("\\s+")]
    | select(.[0] as $n | $names | index($n))
    | { name: .[0], version: .[1], license: .[2], url: .[3], sha256: .[4] }]' < "$sources_txt")"

jq -n \
    --arg config "$config" \
    --arg revision "$REVISION" \
    --arg source_repository "$source_repository" \
    --arg source_tag "$source_tag" \
    --arg source_commit "$source_commit" \
    --arg workflow_commit "$WORKFLOW_COMMIT" \
    --arg build_image "$BUILD_IMAGE" \
    --arg runtime_image "$RUNTIME_IMAGE" \
    --arg target "$target" \
    --arg variant "$variant" \
    --argjson tools "$(cat "$out/tools.json")" \
    --arg addin "$addin" \
    --arg configure_command "$(cat "$out/configure-command.txt")" \
    --argjson dependencies "$dependencies" \
    --argjson libraries "$libraries" \
    --argjson programs "$programs" \
    --arg workflow_run "$WORKFLOW_RUN" \
    --arg built_at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    --arg archive_name "${asset}.tar.xz" \
    --arg archive_sha256 "$sha256" \
    '$ARGS.named' > "$artifacts/${asset}.json"
cat "$artifacts/${asset}.json"
echo "$asset" > "$artifacts/asset.txt"
ls -l "$artifacts"
