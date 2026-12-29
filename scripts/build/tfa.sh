#!/usr/bin/env bash
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib.sh"

require_cmd make "${CROSS_COMPILE}gcc"
ensure_repo "$TFA_DIR" "$TFA_REPO" "$TFA_REF" "TF-A"
echo "==> Building TF-A ($TFA_PLAT, $TFA_BUILD_TYPE)"
make -C "$TFA_DIR" -j"$JOBS" CROSS_COMPILE="$CROSS_COMPILE" PLAT="$TFA_PLAT" DEBUG="$TFA_DEBUG" bl31
