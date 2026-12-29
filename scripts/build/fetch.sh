#!/usr/bin/env bash
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib.sh"

ensure_repo "$TFA_DIR" "$TFA_REPO" "$TFA_REF" "TF-A"
if [ ! -f "$TFA_DIR/contrib/dtc/libfdt/Makefile.libfdt" ]; then
    echo "==> Fetching TF-A submodule (contrib/dtc)"
    git -C "$TFA_DIR" submodule update --init --depth 1 contrib/dtc
fi
ensure_repo "$UBOOT_DIR" "$UBOOT_REPO" "$UBOOT_REF" "U-Boot"
ensure_repo "$LINUX_DIR" "$LINUX_REPO" "$LINUX_REF" "Linux"
