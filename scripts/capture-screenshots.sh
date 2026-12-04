#!/usr/bin/env bash
set -euo pipefail
TROUPE_APP_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
exec python3 "$TROUPE_APP_ROOT/scripts/capture_screenshots.py" "$@"
