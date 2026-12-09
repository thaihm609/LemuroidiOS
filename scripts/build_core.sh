#!/bin/bash
# build_core.sh <core> <github repo> <commit, tag or before:YYYY-MM-DD> <subfolder> <build command>
# Builds a libretro core for iOS arm64 from a fixed commit (the one Lemuroid Android ships, so save
# states are compatible both ways) and packs it into out/<core>_libretro.framework.
set -euo pipefail
core="$1"; repo="$2"; ref="$3"; dir="$4"; cmd="$5"
root="$PWD"
mkdir -p out work
src="work/$core"
rm -rf "$src"
git clone -q --filter=blob:none "https://github.com/$repo" "$src"
if [[ "$ref" == before:* ]]; then
  ref="$(git -C "$src" rev-list -1 --first-parent --before="${ref#before:}T23:59:59" HEAD)"
fi
git -C "$src" checkout -q "$ref"
git -C "$src" submodule update -q --init --recursive --depth 1 || true
echo "$core: $repo @ $(git -C "$src" rev-parse --short HEAD) ($(git -C "$src" log -1 --format=%cs))"
touch "$root/work/.start-$core"
(cd "$src/$dir" && bash -c "$cmd")
# The core itself (…_libretro….dylib), not a helper library built next to it.
dylib="$(find "$src" -name '*_libretro*.dylib' -newer "$root/work/.start-$core" -size +100k | head -n 1)"
[ -n "$dylib" ] || dylib="$(find "$src" -name '*.dylib' -newer "$root/work/.start-$core" -size +100k | head -n 1)"
[ -n "$dylib" ] || { echo "::error::$core: no dylib built"; exit 1; }
lipo -info "$dylib" || true
bash "$root/scripts/pack_core.sh" "$dylib" "$core" out
(cd out && zip -qry "${core}_libretro.framework.zip" "${core}_libretro.framework")
