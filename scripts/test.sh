#!/usr/bin/env bash
# test.sh: checks every endpoint over the network.
# Usage: bash scripts/test.sh <VM_IP>      (default: localhost)
set -euo pipefail

BASE="http://${1:-localhost}:8080"
failed=0

for path in /health /api/games /api/games/1 /api/report; do
    echo "== GET $BASE$path"
    # -f: an HTTP error such as 500 counts as a failure
    if curl -fsS --max-time 10 "$BASE$path"; then
        echo; echo "OK"
    else
        echo "FAILED"; failed=1
    fi
done

exit "$failed"
