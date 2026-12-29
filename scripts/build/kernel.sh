#!/usr/bin/env bash
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib.sh"

RECONFIG="${RECONFIG:-0}"
[ "${1:-}" = "--reconfig" ] && RECONFIG=1

require_cmd make "${CROSS_COMPILE}gcc" flex bison bc
ensure_repo "$LINUX_DIR" "$LINUX_REPO" "$LINUX_REF" "Linux"
echo "==> Building Linux kernel (Image, Image.gz, modules, $DTB_NAME)"
if [ "$RECONFIG" = "1" ] || [ ! -f "$LINUX_DIR/.config" ]; then
    make -C "$LINUX_DIR" ARCH="$ARCH" CROSS_COMPILE="$CROSS_COMPILE" defconfig
    "$LINUX_DIR/scripts/kconfig/merge_config.sh" -m -O "$LINUX_DIR" "$LINUX_DIR/.config" "$CONFIG_DIR/linux.fragment"
    make -C "$LINUX_DIR" ARCH="$ARCH" CROSS_COMPILE="$CROSS_COMPILE" olddefconfig
fi
make -C "$LINUX_DIR" -j"$JOBS" ARCH="$ARCH" CROSS_COMPILE="$CROSS_COMPILE" Image Image.gz modules "$DTB_NAME"
