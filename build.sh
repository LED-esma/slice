#!/bin/bash
# Builds Slice.app (universal) into dist/. Signed with your Developer ID when this Mac has one,
# ad hoc otherwise, so anyone can build from source.
#   ./build.sh
set -euo pipefail
cd "$(dirname "$0")"

xcodegen generate --quiet
# --timestamp: Apple refuses to notarize a signature without a secure timestamp.
SIGN=(CODE_SIGN_IDENTITY="Developer ID Application" CODE_SIGN_STYLE=Manual OTHER_CODE_SIGN_FLAGS=--timestamp)
if ! security find-identity -v -p codesigning 2>/dev/null | grep -q "Developer ID Application"; then
  echo "No Developer ID certificate here: signing ad hoc."
  SIGN=(CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM=)
fi
xcodebuild -project Slice.xcodeproj -scheme Slice -configuration Release \
  -derivedDataPath build -destination 'generic/platform=macOS' ARCHS="arm64 x86_64" ONLY_ACTIVE_ARCH=NO \
  -quiet build "${SIGN[@]}" CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO

rm -rf dist && mkdir -p dist
ditto build/Build/Products/Release/Slice.app dist/Slice.app
codesign --verify --deep --strict dist/Slice.app
if codesign -d --entitlements :- dist/Slice.app 2>/dev/null | grep -q get-task-allow; then
  echo "Signed with the debugging entitlement (get-task-allow): Apple won't notarize it."; exit 1
fi
echo "Built dist/Slice.app"
