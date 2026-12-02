#!/bin/bash
# linux-slim (Linux x86-64 の LGPL shared) を Docker で組み、確かめ、アーカイブと .json にする。
# ワークフロー (build-linux.yml) と手元 (WSL2 の Docker など) で同じものを回す。要るのは bash・git・Docker だけ。
#
#   bash linux-slim/run.sh <依存の tarball の置き場> <FFmpeg のソース> <出力の置き場>
#
#   依存の tarball は fetch-sources.sh で置く。FFmpeg のソースはこの fork のタグを clone したもの (git describe に要る)
#   台本は LF のまま回す (Windows の作業ツリーは CRLF なので、git archive で LF の写しを作る。README の「linux64 の slim」)
#
# 環境変数 (どれも任意):
#   EXTRA_CONFIGURE  試しの組で configure に足す引数。確かめの食い違いでは止めない
#   SOURCE_REPOSITORY .json に書くソースのリポジトリ (既定は FFmpeg のソースの origin)
#   REVISION         同じタグを構成を変えて組み直すときの版。資産名に -r<版> を付ける
#   WORKFLOW_COMMIT  このスクリプトのコミット (既定はこのリポジトリの HEAD)
#   WORKFLOW_RUN     Actions の実行の URL (.json に書く)
#   GPU              wsl にすると、WSL2 の GPU (/dev/dxg) を渡して NVENC と NVDEC も確かめる
#
# 出力 (<出力の置き場>):
#   build.log、root/ (make install の中身)、samples/ (デコードの確かめの見本)、
#   artifacts/<資産名>.tar.xz と .json
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(dirname "$here")"
sources="$(realpath "$1")"
src="$(realpath "$2")"
out="$(realpath -m "$3")"
mkdir -p "$out"

# shellcheck source=images.env
source "$here/images.env"
: "${BUILD_IMAGE:?}" "${RUNTIME_IMAGE:?}"
EXTRA_CONFIGURE="${EXTRA_CONFIGURE:-}"
REVISION="${REVISION:-}"
WORKFLOW_RUN="${WORKFLOW_RUN:-}"
GPU="${GPU:-}"
if [[ -z "${WORKFLOW_COMMIT:-}" ]]; then
    # git archive の写しから回すときは、写したコミットを渡す
    if ! WORKFLOW_COMMIT="$(git -C "$repo" rev-parse HEAD 2> /dev/null)"; then
        echo "::error::git の作業ツリーではありません。WORKFLOW_COMMIT に台本のコミットを渡してください"
        exit 1
    fi
    # 書きかけで組んだものを、コミットのものと取り違えないようにする
    [[ -z "$(git -C "$repo" status --porcelain)" ]] || WORKFLOW_COMMIT="${WORKFLOW_COMMIT}-dirty"
fi
if [[ -n "$REVISION" && ! "$REVISION" =~ ^[0-9]+$ ]]; then
    echo "::error::REVISION は数です: ${REVISION}"
    exit 1
fi

# 組む依存は slim/sources.txt のすべて (この順に組む)
LINUX_DEPS="$(awk '$1 !~ /^#/ && NF { print $1 }' "$repo/slim/sources.txt" | xargs)"
# 足す引数で外す部品は、元の構成の --enable-<種類>=... から抜く (compose-configure.sh)
FF_CONFIGURE="$(bash "$repo/.github/scripts/compose-configure.sh" "$here/configure.txt" "$EXTRA_CONFIGURE")"

image="damuko-ffmpeg-linux-slim-build:local"
docker pull -q "$BUILD_IMAGE"
docker pull -q "$RUNTIME_IMAGE"
docker build --pull=false --build-arg BUILD_IMAGE="$BUILD_IMAGE" -t "$image" "$here"

# 台本 (linux-slim/) はマウントして読む
run() {
    docker run --rm -v "$here:/scripts:ro" -v "$out:/out" "$@"
}

# コンテナは root で書くので、途中で止まっても出力の持ち主をこの利用者に戻す
trap 'run "$image" chown -R "$(id -u):$(id -g)" /out || true' EXIT

# 確かめの 1 段。試しの組 (部品を外す、記号を残すなど) は決めた構成から外れるのが目的なので、
# 結果をログに残すだけで止めない (アーカイブと .json は作る)
check() {
    if ! "$@"; then
        [[ -n "$EXTRA_CONFIGURE" ]] || exit 1
        echo "::warning::試しの組なので、確かめの食い違いでは止めません: $*"
    fi
}

echo "== build"
run -e LINUX_DEPS="$LINUX_DEPS" -e FF_CONFIGURE="$FF_CONFIGURE" \
    -v "$sources:/sources:ro" -v "$src:/src:ro" \
    "$image" bash /scripts/build.sh /sources /src /out 2>&1 | tee "$out/build.log"

echo "== check configure"
check bash "$here/check-configure.sh" "$out/build.log"

echo "== check libraries"
check run "$image" bash /scripts/check-libs.sh /out/root

echo "== check runtime"
gpu_args=()
if [[ "$GPU" == wsl ]]; then
    # WSL2 の GPU。ドライバーの .so は /usr/lib/wsl/lib にある
    gpu_args=(--device /dev/dxg -v /usr/lib/wsl:/usr/lib/wsl:ro -e LD_LIBRARY_PATH=/usr/lib/wsl/lib -e EXPECT_NVIDIA=1)
fi
check run "${gpu_args[@]}" "$RUNTIME_IMAGE" bash /scripts/check-runtime.sh /out/root

echo "== check decode"
# 見本は Debian の ffmpeg (GPL の部品を含む) で作る。見本を作るのに使うだけで、配るものには入らない
rm -rf "$out/samples"
mkdir -p "$out/samples"
run "$BUILD_IMAGE" bash /scripts/make-samples.sh /out/samples
check run "$RUNTIME_IMAGE" bash /scripts/check-decode.sh /out/root /out/samples

echo "== package"
run -e REVISION="$REVISION" -e SOURCE_REPOSITORY="${SOURCE_REPOSITORY:-}" \
    -e WORKFLOW_COMMIT="$WORKFLOW_COMMIT" -e WORKFLOW_RUN="$WORKFLOW_RUN" \
    -e BUILD_IMAGE="$BUILD_IMAGE" -e RUNTIME_IMAGE="$RUNTIME_IMAGE" -e LINUX_DEPS="$LINUX_DEPS" \
    -v "$src:/src:ro" -v "$repo/slim:/slim:ro" \
    "$image" bash /scripts/package.sh /src /slim/sources.txt /out
