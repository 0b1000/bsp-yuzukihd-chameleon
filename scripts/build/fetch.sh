#!/usr/bin/env bash
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib.sh"

ensure_repo "$TFA_DIR" "$TFA_REPO" "$TFA_REF" "TF-A"
ensure_repo "$UBOOT_DIR" "$UBOOT_REPO" "$UBOOT_REF" "U-Boot"
ensure_repo "$LINUX_DIR" "$LINUX_REPO" "$LINUX_REF" "Linux"
