#!/bin/bash
# Builds ios/Frameworks/Kernel.xcframework from the Go kernel with gomobile.
set -euo pipefail
cd "$(dirname "$0")/../kernel"

export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
export PATH="$(go env GOPATH)/bin:$PATH"

../scripts/prepare-sdk.sh
go test ./...

GOMOBILE_VERSION="$(go list -m -f '{{.Version}}' golang.org/x/mobile)"
go install "golang.org/x/mobile/cmd/gomobile@${GOMOBILE_VERSION}"
go install "golang.org/x/mobile/cmd/gobind@${GOMOBILE_VERSION}"

OUT="../Frameworks/Kernel.xcframework"
rm -rf "$OUT"
mkdir -p ../Frameworks
gomobile bind \
  -target=ios,iossimulator -iosversion=16.0 \
  -trimpath -ldflags="-s -w -buildid=" \
  -o "$OUT" ./bind
echo "built $OUT"
