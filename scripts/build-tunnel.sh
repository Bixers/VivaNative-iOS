#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../Tunnel"
sdk=${1:-iphoneos}
case "$sdk" in
  iphoneos) target=arm64-apple-ios17.0 ;;
  iphonesimulator) target=arm64-apple-ios17.0-simulator ;;
  *) exit 2 ;;
esac
mkdir -p "build/$sdk"
go mod tidy
if [[ "$sdk" == iphonesimulator ]]; then go test -timeout 90s -v ./...; fi
export GOOS=ios GOARCH=arm64 CGO_ENABLED=1
export CC="$(xcrun --sdk "$sdk" --find clang)"
export CGO_CFLAGS="-target $target -isysroot $(xcrun --sdk "$sdk" --show-sdk-path)"
export CGO_LDFLAGS="$CGO_CFLAGS"
tags=""
if [[ "$sdk" == iphonesimulator ]]; then tags=vivasim; fi
go build -tags "$tags" -trimpath -buildmode=c-archive -ldflags="-s -w" -o "build/$sdk/libVivaTunnel.a" .
