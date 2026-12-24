#!/bin/zsh
# Builds claude-profiles.app into ./build. Usage: ./build.sh [--install]
set -euo pipefail
cd "${0:A:h}"

APP=build/claude-profiles.app
rm -rf build && mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

swiftc -O -swift-version 5 -target arm64-apple-macos14 \
  -o build/claude-profiles-arm64 Sources/Core.swift Sources/Update.swift Sources/App.swift Sources/main.swift 2>&1 | grep -v "^$" || true
[[ -f build/claude-profiles-arm64 ]] || { echo "Swift build failed"; exit 1; }
swiftc -O -swift-version 5 -target x86_64-apple-macos14 \
  -o build/claude-profiles-x86_64 Sources/Core.swift Sources/Update.swift Sources/App.swift Sources/main.swift
lipo -create -output "$APP/Contents/MacOS/claude-profiles" build/claude-profiles-arm64 build/claude-profiles-x86_64

clang -O2 -arch arm64 -arch x86_64 -mmacosx-version-min=12.0 -framework CoreFoundation \
  -o "$APP/Contents/Resources/profile-launcher" Sources/profile-launcher.c
cp Resources/AppIcon.icns "$APP/Contents/Resources/"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>claude-profiles</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleIdentifier</key><string>local.claude-profiles</string>
  <key>CFBundleName</key><string>claude-profiles</string>
  <key>CFBundleDisplayName</key><string>claude-profiles</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

codesign --force --sign - "$APP/Contents/Resources/profile-launcher"
codesign --force --sign - "$APP"
rm -f build/claude-profiles-arm64 build/claude-profiles-x86_64
echo "Built $APP"

if [[ "${1:-}" == "--install" ]]; then
  rm -rf /Applications/claude-profiles.app
  cp -R "$APP" /Applications/
  mkdir -p "$HOME/.local/bin"
  ln -sf /Applications/claude-profiles.app/Contents/MacOS/claude-profiles "$HOME/.local/bin/claude-profiles"
  echo "Installed /Applications/claude-profiles.app and ~/.local/bin/claude-profiles"
fi
