#!/usr/bin/env bash
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib.sh"

echo "==> Refreshing symlinks in $OUT_DIR"
mkdir -p "$OUT_DIR"
link_if_exists "$TFA_DIR/build/$TFA_PLAT/$TFA_BUILD_TYPE/bl31.bin" "$ART_BL31"
link_if_exists "$UBOOT_DIR/u-boot-sunxi-with-spl.bin" "$ART_UBOOT_WITH_SPL"
link_if_exists "$UBOOT_DIR/u-boot.bin" "$ART_UBOOT_BIN"
link_if_exists "$UBOOT_DIR/spl/sunxi-spl.bin" "$ART_SPL_BIN"
link_if_exists "$LINUX_DIR/arch/arm64/boot/Image" "$ART_IMAGE"
link_if_exists "$LINUX_DIR/arch/arm64/boot/Image.gz" "$ART_IMAGE_GZ"
link_if_exists "$LINUX_DIR/arch/arm64/boot/dts/$DTB_NAME" "$ART_DTB"
ls -lh "$OUT_DIR"
