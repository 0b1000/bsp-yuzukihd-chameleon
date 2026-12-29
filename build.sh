#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$ROOT_DIR/scripts/lib.sh"

RECONFIG=0
usage() {
    cat <<EOF
Usage: $(basename "$0") [--reconfig] <command> [args...]

Build commands (scripts/build/):
  fetch                Clone missing source repos (tfa, u-boot, linux)
  tfa                  Build Arm Trusted Firmware-A (bl31.bin)
  uboot [--reconfig]   Build U-Boot ($UBOOT_DEFCONFIG)
  kernel [--reconfig]  Build Linux Image, Image.gz, modules, and $DTB_NAME
  debian [options]     Build Debian $DEBIAN_SUITE arm64 rootfs & GPT eMMC image
                       ([--rebuild | --pack-only] [--tar-only])
  collect              Refresh artifact symlinks under out/
  all                  Run tfa, uboot, kernel, and collect (default)

Tool commands (scripts/tools/):
  fel [options]        Boot over USB FEL ([--only-uboot] [--no-boot] [--dry-run])
  flash <mode> [opts]  Flash eMMC image (<--fastboot | --ums | --dev PATH>)
  uart <subcmd>        <serve | watch | shell | send | baud | put | get>

Options:
  --reconfig         Re-apply defconfig/fragment for U-Boot and Linux
  -h, --help         Show this help
EOF
}

[ $# -eq 0 ] && set -- all
while [ $# -gt 0 ]; do
    case "$1" in
        --reconfig) RECONFIG=1; shift ;;
        -h|--help)  usage; exit 0 ;;
        *)          break ;;
    esac
done
export RECONFIG
[ $# -eq 0 ] && set -- all

CMD="$1"; shift
case "$CMD" in
    fetch|tfa|uboot|kernel|debian|collect)
        exec "$ROOT_DIR/scripts/build/${CMD}.sh" "$@" ;;
    fel)   exec "$TOOLS_DIR/fel-boot.sh" "$@" ;;
    flash) exec "$TOOLS_DIR/flash-emmc.sh" "$@" ;;
    uart)
        case "${1:-}" in
            put|get) exec python3 "$TOOLS_DIR/uart/xfer.py" "$@" ;;
            *)       exec python3 "$TOOLS_DIR/uart/bridge.py" "$@" ;;
        esac ;;
    all)
        "$ROOT_DIR/scripts/build/tfa.sh"
        "$ROOT_DIR/scripts/build/uboot.sh"
        "$ROOT_DIR/scripts/build/kernel.sh"
        "$ROOT_DIR/scripts/build/collect.sh" ;;
    *) echo "Unknown command: $CMD" >&2; usage >&2; exit 1 ;;
esac
