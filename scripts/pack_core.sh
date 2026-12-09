#!/bin/bash
# pack_core.sh <dylib> <core name, e.g. mgba> <output folder>
# Wraps a libretro dylib into <core>_libretro.framework, ready for LemuroidiOS.app/Frameworks.
set -euo pipefail
dylib="$1"
core="$2"
out="$3"
name="${core}_libretro"
fw="$out/$name.framework"
rm -rf "$fw"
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
# Ad-hoc signature (SideStore / LiveContainer re-sign on install).
codesign --force --sign - "$fw/$name" >/dev/null 2>&1 || true
echo "Packed $fw ($(du -h "$fw/$name" | cut -f1))"
