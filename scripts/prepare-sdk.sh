#!/bin/bash
# Creates kernel/.sdk: a copy of the pinned go-sdk release with its two
# networking files removed. kernel/go.mod replaces go-sdk with this copy, so
# run this once before `go test` or `go build` in kernel/.
#
# Why: the kernel is linked into the cold wallet, which must not contain
# networking code (PRD S4). go-sdk's transaction package imports
# transaction/chaintracker (a WhatsOnChain HTTP client) and util has an HTTP
# helper; nothing the kernel uses refers to either file.
set -euo pipefail
cd "$(dirname "$0")/../kernel"

SDK_VERSION="v1.7.13"
SDK_SUM="h1:J63RvASmbc3Qw18VcWPUrcXS7EaekQlNNyE6f+ji0aY="

info="$(GOFLAGS=-mod=mod go mod download -json "github.com/bsv-blockchain/go-sdk@${SDK_VERSION}")"
sum="$(printf '%s' "$info" | sed -n 's/.*"Sum": "\(.*\)".*/\1/p')"
dir="$(printf '%s' "$info" | sed -n 's/.*"Dir": "\(.*\)".*/\1/p')"
if [ "$sum" != "$SDK_SUM" ]; then
  echo "error: go-sdk ${SDK_VERSION} has checksum $sum, expected $SDK_SUM" >&2
  exit 1
fi

rm -rf .sdk
mkdir .sdk
cp -R "$dir/." .sdk/
chmod -R u+w .sdk
rm -f .sdk/transaction/chaintracker/whatsonchain.go .sdk/util/http-client.go
find .sdk -name '*_test.go' -delete
rm -rf .sdk/docs .sdk/transaction/chaintracker/headers_client

if go list -deps ./bind | grep -E '^(net|net/.*|crypto/tls|os/exec)$'; then
  echo "error: the kernel depends on the networking packages listed above" >&2
  exit 1
fi
echo "prepared kernel/.sdk (go-sdk ${SDK_VERSION}, networking removed)"
