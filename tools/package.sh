#!/bin/bash
# Builds Slice, wraps it in a disk image, and notarizes it with Apple when a profile works.
#
# Uses a notarytool Keychain profile (default "pix-notary"; set NOTARY_PROFILE=<name> to use another).
#
#   tools/package.sh          -> dist/Slice-<version>.dmg (notarized if a profile works)
set -euo pipefail
cd "$(dirname "$0")/.."
PROFILE="${NOTARY_PROFILE:-pix-notary}"
TEAM=$(awk '/DEVELOPMENT_TEAM:/ {gsub(/"/, ""); print $2; exit}' project.yml)

./build.sh
VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" dist/Slice.app/Contents/Info.plist)
DMG="dist/Slice-$VERSION.dmg"

rm -rf build/dmg "$DMG" && mkdir -p build/dmg
ditto dist/Slice.app build/dmg/Slice.app
ln -s /Applications build/dmg/Applications
hdiutil create -quiet -volname "Slice" -srcfolder build/dmg -fs HFS+ -format UDZO "$DMG"
rm -rf build/dmg
# Sign by hash: this Mac can list the same certificate twice, which makes the name ambiguous.
HASH=$(security find-identity -v -p codesigning 2>/dev/null | awk '/Developer ID Application/ {print $2; exit}')
if [[ -z "$HASH" ]]; then
  echo "Built $DMG (not signed: no Developer ID certificate on this Mac)."
  exit 0
fi
codesign --sign "$HASH" --timestamp "$DMG"

CHECK=$(xcrun notarytool history --keychain-profile "$PROFILE" 2>&1 || true)
if echo "$CHECK" | grep -q "agreement"; then
  echo "Built $DMG (signed, not notarized)."
  echo "Apple needs you to accept the latest Developer agreement: sign in at https://developer.apple.com/account, accept it, then run tools/package.sh again."
elif ! echo "$CHECK" | grep -qiE "error|no keychain"; then
  echo "Notarizing (a few minutes)..."
  xcrun notarytool submit "$DMG" --keychain-profile "$PROFILE" --wait
  xcrun stapler staple "$DMG"
  spctl --assess --type open --context context:primary-signature -v "$DMG"
  echo "Ready to share: $DMG"
else
  echo "Built $DMG (signed, not notarized)."
  echo "To notarize, run once:  xcrun notarytool store-credentials $PROFILE --apple-id <your Apple ID> --team-id $TEAM"
  echo "then run tools/package.sh again."
fi
