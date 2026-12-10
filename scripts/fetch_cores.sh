#!/bin/bash
# Downloads iOS (arm64) libretro cores from the official libretro buildbot and wraps each
# dylib into a framework, ready to be copied into LemuroidiOS.app/Frameworks.
set -euo pipefail

BASE="https://buildbot.libretro.com/nightly/apple/ios-arm64/latest"
OUT="cores"
TMP="$(mktemp -d)"
REQUIRED="snes9x mgba fceumm gambatte genesis_plus_gx"
# Nintendo DS: melonDS like Lemuroid Android, DeSmuME if melonDS is not on the buildbot.
NDS_CANDIDATES="melonds desmume"
# Arcade: FinalBurn Neo like Lemuroid Android, MAME 2003-Plus as a fallback.
ARCADE_CANDIDATES="fbneo mame2003_plus"

rm -rf "$OUT"
mkdir -p "$OUT"

# First choice: cores built from the same commits as Lemuroid Android (workflow "Build cores"), so
# save states made on the iPhone open on Android. The buildbot's latest nightlies are the fallback.
PINNED="mgba snes9x fceumm gambatte genesis_plus_gx melonds fbneo"
REPO="${GITHUB_REPOSITORY:-thaihm609/LemuroidiOS}"
pinned_list=""
for core in $PINNED; do
  zip="$TMP/pinned-$core.zip"
  if curl -fsSL --retry 3 -o "$zip" "https://github.com/$REPO/releases/download/cores-android/${core}_libretro.framework.zip"; then
    unzip -o -q "$zip" -d "$OUT"
    pinned_list="$pinned_list $core"
  fi
done
echo "::notice::Cores matching Lemuroid Android:${pinned_list:- none (run the Build cores workflow)}"

# Downloads <core> into cores/<core>_libretro.framework. Returns 1 when the buildbot does not have it.
pack() {
  local core="$1"
  [ -d "$OUT/${core}_libretro.framework" ] && return 0  # already have the Android version
  local name="${core}_libretro"
  local zip="$TMP/$core.zip"
  local ok=0
  # Most cores are named <core>_libretro_ios.dylib.zip, a few (mgba) <core>_libretro.dylib.zip.
  for file in "${name}_ios.dylib.zip" "${name}.dylib.zip"; do
    if curl -fsSL --retry 3 -o "$zip" "$BASE/$file"; then ok=1; break; fi
  done
  [ "$ok" = 1 ] || return 1

  mkdir -p "$TMP/$core"
  unzip -o -q "$zip" -d "$TMP/$core"
  local dylib
  dylib="$(find "$TMP/$core" -name '*.dylib' | head -n 1)"
  if [ -z "$dylib" ]; then
    echo "::warning::No dylib inside $zip"
    return 1
  fi

  local fw="$OUT/$name.framework"
  mkdir -p "$fw"
  cp "$dylib" "$fw/$name"
  install_name_tool -id "@rpath/$name.framework/$name" "$fw/$name"
  cat > "$fw/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleExecutable</key><string>$name</string>
  <key>CFBundleIdentifier</key><string>com.sun.lemuroid.ios.core.${core//_/-}</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleName</key><string>$name</string>
  <key>CFBundlePackageType</key><string>FMWK</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>CFBundleSupportedPlatforms</key><array><string>iPhoneOS</string></array>
  <key>MinimumOSVersion</key><string>15.0</string>
</dict>
</plist>
PLIST
  # Ad-hoc signature (SideStore re-signs everything with your own certificate on install).
  codesign --force --sign - "$fw/$name" >/dev/null 2>&1 || true
  echo "Packed $fw ($(du -h "$fw/$name" | cut -f1))"
}

for core in $REQUIRED; do
  if ! pack "$core"; then
    echo "::error::Could not download core $core"
    exit 1
  fi
done

# Optional: without a DS core the build still succeeds and .nds games report the missing core.
nds=""
for core in $NDS_CANDIDATES; do
  if pack "$core"; then
    nds="$core"
    break
  fi
done
if [ -n "$nds" ]; then
  echo "::notice::Nintendo DS core: $nds"
else
  echo "::warning::No Nintendo DS core on the buildbot (tried: $NDS_CANDIDATES)"
fi

# Optional as well: arcade zips then report the missing core.
arcade=""
for core in $ARCADE_CANDIDATES; do
  if pack "$core"; then
    arcade="$core"
    break
  fi
done
if [ -n "$arcade" ]; then
  echo "::notice::Arcade core: $arcade"
else
  echo "::warning::No arcade core on the buildbot (tried: $ARCADE_CANDIDATES)"
fi

# Neo Geo .neo files (TerraOnion format): Geolith, built from the same commit as the Android one
# (release cores-2026.12.08) so save states move between the apps; the buildbot as a fallback.
if curl -fsSL --retry 3 -o "$TMP/geolith.zip" "https://github.com/$REPO/releases/download/cores-2026.12.08/geolith_libretro.framework.zip"; then
  unzip -o -q "$TMP/geolith.zip" -d "$OUT"
  echo "::notice::Neo Geo (.neo) core: geolith (same commit as Android)"
elif pack geolith; then
  echo "::notice::Neo Geo (.neo) core: geolith"
else
  echo "::warning::Geolith is not on the buildbot: .neo games report the missing core"
fi

rm -rf "$TMP"
