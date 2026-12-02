#!/bin/bash
# slim/sources.txt の依存の tarball を取り、SHA-256 を確かめて <置き場>/<名前>.tar.xz (.tar.gz) に置く。
# 引数: <sources.txt> <置き場> <名前...>
set -euo pipefail
list="$1"
dest="$2"
shift 2
want=" $* "

mkdir -p "$dest"
found=0
while read -r name version license url sha256; do
    [[ -z "$name" || "$name" == \#* ]] && continue
    [[ "$want" == *" ${name} "* ]] || continue
    case "$url" in
        *.tar.xz) ext=tar.xz ;;
        *.tar.gz) ext=tar.gz ;;
        *) echo "::error::tarball の形が分かりません: ${url}"; exit 1 ;;
    esac
    file="${dest}/${name}.${ext}"
    # 配布の形 (.tar.gz と .tar.xz) が変わったとき、build.sh が古い形のものを拾わないようにする
    for old in "${dest}/${name}".tar.*; do
        [[ "$old" == "$file" || ! -e "$old" ]] || rm -f "$old"
    done
    # 取ってあれば SHA-256 だけ確かめる (手元で回し直すとき)
    if [[ ! -f "$file" ]] || ! echo "${sha256}  ${file}" | sha256sum -c --quiet - > /dev/null 2>&1; then
        curl -fsSL --retry 3 -o "$file" "$url" < /dev/null
    fi
    echo "${sha256}  ${file}" | sha256sum -c -
    echo "${name} ${version}"
    found=$((found + 1))
done < "$list"

if [[ "$found" -ne "$#" ]]; then
    echo "::error::sources.txt に無い名前があります: $*"
    exit 1
fi
