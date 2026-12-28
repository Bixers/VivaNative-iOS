#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
command -v xcodegen >/dev/null || { echo 'Install XcodeGen first: brew install xcodegen'; exit 1; }
bash scripts/build-tunnel.sh iphoneos
xcodegen generate
xcodebuild -project VivaNative.xcodeproj -scheme VivaNative -configuration Release \
  -sdk iphoneos -destination 'generic/platform=iOS' -derivedDataPath build \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY='' build
mkdir -p package/Payload
cp -R build/Build/Products/Release-iphoneos/VivaNative.app package/Payload/
(cd package && zip -qry ../VivaNative-1.2.6-unsigned.ipa Payload)
shasum -a 256 VivaNative-1.2.6-unsigned.ipa
