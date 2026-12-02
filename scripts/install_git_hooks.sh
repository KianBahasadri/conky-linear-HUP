#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd -- "$SCRIPT_DIR/.." && pwd)"

git -C "$ROOT" config core.hooksPath .githooks
printf 'Configured git core.hooksPath to .githooks in %s\n' "$ROOT"
