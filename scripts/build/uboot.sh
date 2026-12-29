#!/usr/bin/env bash
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib.sh"

RECONFIG="${RECONFIG:-0}"
[ "${1:-}" = "--reconfig" ] && RECONFIG=1

require_cmd make "${CROSS_COMPILE}gcc" flex bison dtc
ensure_repo "$UBOOT_DIR" "$UBOOT_REPO" "$UBOOT_REF" "U-Boot"
BL31="$TFA_DIR/build/$TFA_PLAT/$TFA_BUILD_TYPE/bl31.bin"
test -f "$BL31" || { echo "ERROR: BL31 not found at $BL31 (run './build.sh tfa' first)" >&2; exit 1; }

echo "==> Building U-Boot ($UBOOT_DEFCONFIG)"
if [ "$RECONFIG" = "1" ] || [ ! -f "$UBOOT_DIR/.config" ]; then
    make -C "$UBOOT_DIR" CROSS_COMPILE="$CROSS_COMPILE" BL31="$BL31" SCP=/dev/null "$UBOOT_DEFCONFIG"
    if [ -f "$CONFIG_DIR/u-boot.fragment" ]; then
        "$UBOOT_DIR/scripts/kconfig/merge_config.sh" -m -O "$UBOOT_DIR" "$UBOOT_DIR/.config" "$CONFIG_DIR/u-boot.fragment"
        make -C "$UBOOT_DIR" CROSS_COMPILE="$CROSS_COMPILE" BL31="$BL31" SCP=/dev/null olddefconfig
    fi
fi
make -C "$UBOOT_DIR" -j"$JOBS" CROSS_COMPILE="$CROSS_COMPILE" BL31="$BL31" SCP=/dev/null
