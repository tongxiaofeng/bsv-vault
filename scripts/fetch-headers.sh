#!/bin/bash
# Downloads every mainnet block header up to the built-in checkpoint and writes
# Resources/headers_main.bin (80 bytes per header, heights 0..checkpoint).
# The result is checked header by header (linkage and proof of work) and against
# the SHA-256 pinned in kernel/chain, so the download source need not be trusted.
set -euo pipefail
cd "$(dirname "$0")/.."
API="${BSV_HEADERS_API:-https://api.whatsonchain.com/v1/bsv/main}"
DIR=build/headers
mkdir -p "$DIR" Resources
get() { curl -fsS --retry 6 --retry-all-errors --retry-delay 3 --connect-timeout 15 -m 120 "$1" -o "$2.part" && mv "$2.part" "$2"; }
get "$API/block/headers/resources" "$DIR/res.json"
python3 - "$DIR" > "$DIR/list.txt" <<'PY'
import json, sys
for u in json.load(open(sys.argv[1] + "/res.json"))["files"]:
    name = u.rsplit("/", 1)[1]
    if name.split("_")[0].isdigit():
        print(u)
PY
while read -r url; do
  f="$DIR/$(basename "$url")"
  [ -s "$f" ] || { echo "fetch $(basename "$url")"; get "$url" "$f"; sleep 0.4; }
done < "$DIR/list.txt"
(cd kernel && go run ./cmd/mkhistory -dir "../$DIR" -out ../Resources/headers_main.bin "$@")
