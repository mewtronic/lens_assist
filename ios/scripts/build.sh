#!/usr/bin/env bash
# Builds an unsigned Buddy.ipa on a Mac with Xcode (sign it when sideloading).
set -euo pipefail
cd "$(dirname "$0")/.."
export PATH=/opt/homebrew/bin:$PATH
./scripts/fetch_speaker_models.sh
./scripts/fetch_food_models.sh
mkdir -p BuddyAdapter FoodModelsCompiled/FoodModels   # bundled folders may be empty; the app checks their contents
xcodegen generate --quiet
xcodebuild -project Buddy.xcodeproj -scheme Buddy -configuration Release -sdk iphoneos \
  -destination 'generic/platform=iOS' -derivedDataPath build/dd \
  -skipMacroValidation -skipPackagePluginValidation \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO build 2>&1 | tee build/xcodebuild.log | \
  grep -E "error:|warning: .*(deprecated|unused)|BUILD (SUCCEEDED|FAILED)|Resolve Package" | grep -v "^\s*$" | head -80
grep -q "BUILD SUCCEEDED" build/xcodebuild.log || exit 1
rm -rf build/Payload build/Buddy.ipa && mkdir -p build/Payload
cp -R build/dd/Build/Products/Release-iphoneos/Buddy.app build/Payload/
(cd build && zip -qry Buddy.ipa Payload)
ls -lh build/Buddy.ipa
