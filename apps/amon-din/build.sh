#!/bin/sh
# Tests and builds "Amon Dîn.app" into .build/, and with --install puts it in
# /Applications. Needs Xcode, which is why this is not a Nix package.
set -eu
cd "$(dirname "$0")"
swift test
swift build -c release
app=".build/Amon Dîn.app"
rm -rf "$app" .build/icon.iconset
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" .build/icon.iconset
cp "$(swift build -c release --show-bin-path)/AmonDin" "$app/Contents/MacOS/AmonDin"
swift icon.swift .build/icon.iconset
iconutil -c icns -o "$app/Contents/Resources/icon.icns" .build/icon.iconset
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Amon Dîn</string>
  <key>CFBundleDisplayName</key><string>Amon Dîn</string>
  <key>CFBundleIdentifier</key><string>io.saldivar.amon-din</string>
  <key>CFBundleShortVersionString</key><string>2.0</string>
  <key>CFBundleVersion</key><string>2</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleExecutable</key><string>AmonDin</string>
  <key>CFBundleIconFile</key><string>icon</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST
codesign --force --sign - "$app"
echo "built $PWD/$app"
if [ "${1:-}" = --install ]; then
  # Beside it first: a failed copy must not leave no app at all.
  new="/Applications/.Amon Dîn.new.app"
  rm -rf "$new"
  ditto "$app" "$new"
  if [ -e "/Applications/Amon Dîn.app" ]; then
    chmod -R u+w "/Applications/Amon Dîn.app" # the earlier one came from the Nix store
    rm -rf "/Applications/Amon Dîn.app"
  fi
  mv "$new" "/Applications/Amon Dîn.app"
  echo "installed /Applications/Amon Dîn.app"
fi
