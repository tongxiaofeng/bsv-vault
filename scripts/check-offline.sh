#!/bin/bash
# Fails if network-capable code appears where the cold wallet runs.
#
# The cold wallet is ColdVault/ plus the code it shares with the hot wallet
# (App/, Shared/) and the Go kernel. Only HotVault/ may talk to the network.
# ColdVault/NetworkGuard.swift is allowed NWPathMonitor: it only watches
# whether a network exists, so the cold wallet can refuse to work.
set -euo pipefail
cd "$(dirname "$0")/.."

status=0

pattern='URLSession|URLRequest|NSURLConnection|NWConnection|NWListener|NWBrowser|NWEndpoint|CFStream|CFSocket|[^A-Za-z]Socket|WKWebView|SFSafariViewController|ASWebAuthenticationSession|UIApplication\.shared\.open|openURL|(^|[^A-Za-z])Link\(|MultipeerConnectivity|CoreBluetooth|CloudKit|NSUbiquitous'
if hits=$(grep -rnE "$pattern" ColdVault Shared App --include='*.swift'); then
  echo "Network-capable API in cold-wallet code:" >&2
  echo "$hits" >&2
  status=1
fi

if hits=$(grep -rn "import Network" ColdVault Shared App --include='*.swift' | grep -v '^ColdVault/NetworkGuard.swift:'); then
  echo "import Network outside NetworkGuard.swift:" >&2
  echo "$hits" >&2
  status=1
fi

if hits=$(cd kernel && go list -deps ./bind | grep -E '^(net|net/.*|crypto/tls)$'); then
  echo "The Go kernel depends on networking packages:" >&2
  echo "$hits" >&2
  status=1
fi

[ $status -eq 0 ] && echo "Offline check passed: no network code in the cold wallet."
exit $status
