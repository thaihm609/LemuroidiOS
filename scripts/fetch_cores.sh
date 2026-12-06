#!/bin/bash
# Downloads iOS (arm64) libretro cores from the official libretro buildbot and wraps each
# dylib into a framework, ready to be copied into LemuroidiOS.app/Frameworks.
set -euo pipefail

BASE="https://buildbot.libretro.com/nightly/apple/ios-arm64/latest"
OUT="cores"
TMP="$(mktemp -d)"
REQUIRED="snes9x mgba fceumm gambatte genesis_plus_gx"

rm -rf "$OUT"
mkdir -p "$OUT"

for core in $REQUIRED; do
  name="${core}_libretro"
  zip="$TMP/$core.zip"
  ok=0
  # Most cores are named <core>_libretro_ios.dylib.zip, a few (mgba) <core>_libretro.dylib.zip.
  for file in "${name}_ios.dylib.zip" "${name}.dylib.zip"; do
    if curl -fsSL --retry 3 -o "$zip" "$BASE/$file"; then ok=1; break; fi
  done
  if [ "$ok" != 1 ]; then
    echo "::error::Could not download core $core"
    exit 1
  fi

  mkdir -p "$TMP/$core"
  unzip -o -q "$zip" -d "$TMP/$core"
  dylib="$(find "$TMP/$core" -name '*.dylib' | head -n 1)"
  if [ -z "$dylib" ]; then
    echo "::error::No dylib inside $zip"
    exit 1
  fi

  fw="$OUT/$name.framework"
  mkdir -p "$fw"
  cp "$dylib" "$fw/$name"
  install_name_tool -id "@rpath/$name.framework/$name" "$fw/$name"
  cat > "$fw/Info.plist" <<EOF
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
EOF
  # Ad-hoc signature (SideStore re-signs everything with your own certificate on install).
  codesign --force --sign - "$fw/$name" >/dev/null 2>&1 || true
  echo "Packed $fw ($(du -h "$fw/$name" | cut -f1))"
done

rm -rf "$TMP"
