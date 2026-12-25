#!/bin/bash
# Builds build/Token Ledger.app.
#   --install     copy it to ~/Applications and start it
#   --universal   for Apple silicon and Intel
#   --zip         also pack build/Token-Ledger-VERSION.zip
# Environment: VERSION, BUNDLE_ID, REPOSITORY (link in the About tab), SIGN_IDENTITY ("-" signs for this Mac only)
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION="${VERSION:-1.0.0}" BUNDLE_ID="${BUNDLE_ID:-local.tokenledger}" REPOSITORY="${REPOSITORY:-https://github.com/ShuoleiWang/token-ledger}" SIGN_IDENTITY="${SIGN_IDENTITY:--}"
FLAGS=(-c release --product TokenLedger); INSTALL= ZIP=
for a in "$@"; do case "$a" in
  --universal) FLAGS+=(--arch arm64 --arch x86_64);; --install) INSTALL=1;; --zip) ZIP=1;; *) sed -n '2,6p' "$0"; exit 2;;
esac; done

swift build "${FLAGS[@]}"
APP="build/Token Ledger.app"
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$(swift build "${FLAGS[@]}" --show-bin-path)/TokenLedger" "$APP/Contents/MacOS/TokenLedger"
cp -R Localization/*.lproj Resources/AppIcon.icns LICENSE THIRD_PARTY_NOTICES.md "$APP/Contents/Resources/"
LANGUAGES=$(for l in Localization/*.lproj; do echo "<string>$(basename "$l" .lproj)</string>"; done)
cat > "$APP/Contents/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleName</key><string>Token Ledger</string>
  <key>CFBundleDisplayName</key><string>Token Ledger</string>
  <key>CFBundleExecutable</key><string>TokenLedger</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleLocalizations</key><array>$LANGUAGES</array>
  <key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSHumanReadableCopyright</key><string>MIT License</string>
  <key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/></dict>
  <key>TLRepository</key><string>$REPOSITORY</string>
</dict></plist>
P
codesign --force --sign "$SIGN_IDENTITY" ${HARDENED:+--options runtime --timestamp} "$APP"
echo "Built $APP"
if [ -n "$ZIP" ]; then ditto -c -k --keepParent "$APP" "build/Token-Ledger-$VERSION.zip"; echo "Packed build/Token-Ledger-$VERSION.zip"; fi
if [ -n "$INSTALL" ]; then
  pkill -x TokenLedger 2>/dev/null && sleep 1 || true
  mkdir -p ~/Applications; rm -rf ~/Applications/"Token Ledger.app"; cp -R "$APP" ~/Applications/
  open ~/Applications/"Token Ledger.app"; echo "Installed and started ~/Applications/Token Ledger.app"
fi
