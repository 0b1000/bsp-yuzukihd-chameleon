#!/usr/bin/env bash
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib.sh"

LOAD_KERNEL=1 DO_BOOT=1 DRY_RUN=0
while [ $# -gt 0 ]; do
    case "$1" in
        --only-uboot) LOAD_KERNEL=0 ;;
        --no-boot)    DO_BOOT=0 ;;
        --dry-run)    DRY_RUN=1 ;;
        -h|--help)
            cat <<EOF
Usage: $(basename "$0") [--only-uboot] [--no-boot] [--dry-run]

Boot H616 YuzukiHD Chameleon over USB FEL using sunxi-fel.

Options:
  --only-uboot   Upload SPL + U-Boot only (skip Image.gz, DTB, RAM boot script)
  --no-boot      Load via 'spl' instead of booting 'uboot'
  --dry-run      Print the sunxi-fel command without executing it
EOF
            exit 0 ;;
        *) echo "Unknown option: $1" >&2; exit 1 ;;
    esac
    shift
done

[ "$DRY_RUN" = "0" ] && require_cmd "$SUNXI_FEL"
test -f "$ART_UBOOT_WITH_SPL" || { echo "ERROR: Missing $ART_UBOOT_WITH_SPL (run './build.sh collect')" >&2; exit 1; }
TMP_DIR=""
trap '[ -n "$TMP_DIR" ] && rm -rf "$TMP_DIR"' EXIT
RAM_BOOT_SCR=""
if [ "$LOAD_KERNEL" = "1" ]; then
    for f in "$ART_IMAGE_GZ" "$ART_DTB"; do
        test -f "$f" || { echo "ERROR: Missing $f (run './build.sh collect')" >&2; exit 1; }
    done
    if [ "$DRY_RUN" = "1" ]; then
        RAM_BOOT_SCR="<tmp>/boot.scr"
    else
        require_cmd mkimage
        TMP_DIR="$(mktemp -d)"
        cat > "$TMP_DIR/boot.cmd" <<BOOTCMD
echo "=== YuzukiHD Chameleon FEL RAM Boot ==="
setenv bootargs "console=ttyS0,115200 earlycon=uart8250,mmio32,0x05000000 root=PARTUUID=$DEBIAN_ROOT_PARTUUID rootfstype=ext4 rw rootwait loglevel=5 clk_ignore_unused"
unzip $KERNEL_COMP_ADDR_R \${kernel_addr_r}
booti \${kernel_addr_r} - \${fdt_addr_r}
BOOTCMD
        RAM_BOOT_SCR="$TMP_DIR/boot.scr"
        mkimage -C none -A arm64 -T script -d "$TMP_DIR/boot.cmd" "$RAM_BOOT_SCR" >/dev/null
    fi
fi

ACTION="uboot"
[ "$DO_BOOT" = "0" ] && ACTION="spl"
CMD=("$SUNXI_FEL" -v -p "$ACTION" "$ART_UBOOT_WITH_SPL")
[ "$LOAD_KERNEL" = "1" ] && CMD+=(write "$KERNEL_COMP_ADDR_R" "$ART_IMAGE_GZ" write "$FDT_ADDR_R" "$ART_DTB" write "$SCRIPT_ADDR_R" "$RAM_BOOT_SCR")

echo "+ ${CMD[*]}"
if [ "$DRY_RUN" = "0" ]; then
    "${CMD[@]}"
    if [ "$DO_BOOT" = "1" ]; then
    echo "Done. Check UART ($UART_PORT @ $UART_BAUD)."
fi
fi
