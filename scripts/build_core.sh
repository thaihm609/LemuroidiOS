#!/bin/bash
# build_core.sh <platform ios|android> <core> <github repo> <commit, tag or before:YYYY-MM-DD> <subfolder> <build command>
# Builds a libretro core from a fixed commit. iOS and Android use the same commits, so save states
# move between the two apps. Output in out/:
#   ios:     <core>_libretro.framework.zip
#   android: android-<ABI>-lib<core>_libretro_android.so (Lemuroid's file name, ABI prefixed;
#            ABI from the environment, arm64-v8a by default)
set -euo pipefail
platform="$1"; core="$2"; repo="$3"; ref="$4"; dir="$5"; cmd="$6"
ABI="${ABI:-arm64-v8a}"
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
echo "$core ($platform): $repo @ $(git -C "$src" rev-parse --short HEAD) ($(git -C "$src" log -1 --format=%cs))"
echo "$core $repo $(git -C "$src" rev-parse HEAD)" > "out/$platform-$core.commit"
touch "$root/work/.start-$core"
(cd "$src/$dir" && bash -c "$cmd")

newer() { find "$src" -name "$1" -newer "$root/work/.start-$core" -size +100k; }

if [ "$platform" = ios ]; then
  # The core itself (…_libretro….dylib), not a helper library built next to it.
  dylib="$(newer '*_libretro*.dylib' | head -n 1)"
  [ -n "$dylib" ] || dylib="$(newer '*.dylib' | head -n 1)"
  [ -n "$dylib" ] || { echo "::error::$core: no dylib built"; exit 1; }
  lipo -info "$dylib" || true
  bash "$root/scripts/pack_core.sh" "$dylib" "$core" out
  (cd out && zip -qry "${core}_libretro.framework.zip" "${core}_libretro.framework" && rm -rf "${core}_libretro.framework")
else
  # ndk-build: libs/<ABI>/*.so is the stripped library; CMake: the build folder.
  so="$(newer '*.so' | grep "/libs/$ABI/" | head -n 1 || true)"
  [ -n "$so" ] || so="$(newer '*libretro*.so' | grep -v '/obj/' | head -n 1 || true)"
  [ -n "$so" ] || { echo "::error::$core: no .so built"; exit 1; }
  file "$so" || true
  cp "$so" "out/android-$ABI-lib${core}_libretro_android.so"
  ls -l "out/android-$ABI-lib${core}_libretro_android.so"
fi
