#!/usr/bin/env bash
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib.sh"

IMG="$ART_DEBIAN_IMG" DEV=""
USE_UMS=0 USE_FASTBOOT=0 NO_FEL=0 NO_REBOOT=0 ASSUME_YES=0 DRY_RUN=0 WAIT_SEC=120
UMS_STARTED=0 TMP_FB_DIR=""
SUDO=()
[ "$(id -u)" -ne 0 ] && SUDO=(sudo)
UART_BRIDGE="$TOOLS_DIR/uart/bridge.py"

usage() {
    cat <<EOF
Usage: $(basename "$0") <--fastboot | --ums | --dev /dev/sdX> [options]

Mode (choose one):
  --fastboot     Boot U-Boot via FEL, flash U-Boot/GPT/boot/rootfs via fastboot
  --ums          Boot U-Boot via FEL, expose eMMC via UMS and dd full image
  --dev /dev/sdX Write image directly to an existing block device

Options:
  --img PATH     Image to flash (default: $ART_DEBIAN_IMG)
  --no-fel       [--fastboot | --ums] Reuse an already-running U-Boot prompt
  --no-reboot    [--fastboot] Stay in U-Boot instead of rebooting
  --wait SEC     [--fastboot | --ums] Seconds to wait for USB device (default: $WAIT_SEC)
  -y, --yes      Skip confirmation prompt
  --dry-run      Print actions without writing to any disk or starting FEL
EOF
}

trap '[ -n "$TMP_FB_DIR" ] && rm -rf "$TMP_FB_DIR"' EXIT

while [ $# -gt 0 ]; do
    case "$1" in
        --ums)       USE_UMS=1 ;;
        --fastboot)  USE_FASTBOOT=1 ;;
        --no-fel)    NO_FEL=1 ;;
        --no-reboot) NO_REBOOT=1 ;;
        --dev)       DEV="${2:?missing device path}"; shift ;;
        --img)       IMG="${2:?missing image path}"; shift ;;
        --wait)      WAIT_SEC="${2:?missing seconds}"; shift ;;
        -y|--yes)    ASSUME_YES=1 ;;
        --dry-run)   DRY_RUN=1 ;;
        -h|--help)   usage; exit 0 ;;
        *) echo "Unknown option: $1" >&2; usage >&2; exit 1 ;;
    esac
    shift
done

if [ "$USE_UMS" = "0" ] && [ "$USE_FASTBOOT" = "0" ] && [ -z "$DEV" ]; then
    echo "ERROR: Specify --fastboot, --ums, or --dev /dev/sdX." >&2; usage >&2; exit 1
fi
test -f "$IMG" || { echo "ERROR: Image not found: $IMG (run './build.sh debian' first)" >&2; exit 1; }

require_uart() {
    test -S "$UART_SOCK" || {
        echo "ERROR: UART bridge socket not found: $UART_SOCK" >&2
        echo "Start it first: ./build.sh uart serve --port $UART_PORT" >&2
        exit 1
    }
}

wait_fastboot() {
    local deadline=$(( $(date +%s) + WAIT_SEC ))
    while [ "$(date +%s)" -lt "$deadline" ]; do
        "${SUDO[@]}" fastboot devices 2>/dev/null | grep -q 'fastboot$' && return 0
        sleep 1
    done
    echo "ERROR: Timed out waiting for fastboot device (1f3a:1010)." >&2
    return 1
}

if [ "$USE_FASTBOOT" = "1" ]; then
    require_cmd fastboot
    test -f "$ART_UBOOT_WITH_SPL" || { echo "ERROR: Missing $ART_UBOOT_WITH_SPL" >&2; exit 1; }
    UBOOT_SECTORS_HEX="$(printf '0x%x' $(( ($(stat -Lc%s "$ART_UBOOT_WITH_SPL") + 511) / 512 )))"
    if [ "$ASSUME_YES" = "0" ] && [ "$DRY_RUN" = "0" ]; then
        read -r -p "OVERWRITE eMMC (mmc 1) via fastboot using $IMG? Type 'yes': " ANS
        [ "$ANS" = "yes" ] || { echo "Aborted."; exit 1; }
    fi

    echo "[1/4] Preparing U-Boot..."
    if [ "$NO_FEL" = "0" ]; then
        if [ "$DRY_RUN" = "1" ]; then echo "+ $TOOLS_DIR/fel-boot.sh --only-uboot"
        else "$TOOLS_DIR/fel-boot.sh" --only-uboot; fi
    fi

    echo "[2/4] Writing u-boot-sunxi-with-spl.bin ($UBOOT_SECTORS_HEX sectors) @ 256 KiB..."
    if [ "$DRY_RUN" = "1" ]; then
        echo "+ uart: fastboot usb 0"
        echo "+ fastboot stage $ART_UBOOT_WITH_SPL"
        echo "+ uart: mmc dev 1 && mmc erase 0x10 0x40; mmc write 0x42000000 0x200 $UBOOT_SECTORS_HEX"
    else
        require_uart
        python3 "$UART_BRIDGE" send "" --sock "$UART_SOCK" --wait 8 --expect "=> " >/dev/null || true
        python3 "$UART_BRIDGE" send "fastboot usb 0" --sock "$UART_SOCK" --wait 2 >/dev/null || true
        wait_fastboot
        "${SUDO[@]}" fastboot stage "$ART_UBOOT_WITH_SPL"
        python3 "$UART_BRIDGE" send $'\x03' --raw --sock "$UART_SOCK" --wait 2 --expect "=> " >/dev/null
        python3 "$UART_BRIDGE" send "mmc dev 1 && mmc erase 0x10 0x40; mmc write 0x42000000 0x200 $UBOOT_SECTORS_HEX" --sock "$UART_SOCK" --wait 6 --expect "=> " >/dev/null
    fi

    echo "[3/4] Flashing gpt/boot/rootfs via fastboot..."
    if [ "$DRY_RUN" = "1" ]; then
        echo "+ extract gpt.bin/boot.img/rootfs.img, resize2fs -M rootfs.img"
        echo "+ fastboot flash gpt/boot/rootfs"
        [ "$NO_REBOOT" = "0" ] && echo "+ fastboot reboot"
        exit 0
    fi
    TMP_FB_DIR="$(mktemp -d)"
    dd if="$IMG" of="$TMP_FB_DIR/gpt.bin" bs=512 count=34 status=none
    read -r BOOT_START BOOT_SIZE < <(sfdisk -d "$IMG" | awk -F'[:,= ]+' '/1 :/{for(i=1;i<=NF;i++){if($i=="start")s=$(i+1);if($i=="size")z=$(i+1)}print s,z}')
    read -r ROOT_START ROOT_SIZE < <(sfdisk -d "$IMG" | awk -F'[:,= ]+' '/2 :/{for(i=1;i<=NF;i++){if($i=="start")s=$(i+1);if($i=="size")z=$(i+1)}print s,z}')
    ROOT_SIZE=$(( (ROOT_SIZE / 8) * 8 ))
    dd if="$IMG" of="$TMP_FB_DIR/boot.img" bs=512 skip="$BOOT_START" count="$BOOT_SIZE" status=none
    dd if="$IMG" of="$TMP_FB_DIR/rootfs.img" bs=512 skip="$ROOT_START" count="$ROOT_SIZE" status=none
    e2fsck -f -p "$TMP_FB_DIR/rootfs.img" >/dev/null
    resize2fs -M "$TMP_FB_DIR/rootfs.img"

    python3 "$UART_BRIDGE" send "fastboot usb 0" --sock "$UART_SOCK" --wait 2 >/dev/null || true
    wait_fastboot
    "${SUDO[@]}" fastboot flash gpt "$TMP_FB_DIR/gpt.bin"
    "${SUDO[@]}" fastboot flash boot "$TMP_FB_DIR/boot.img"
    "${SUDO[@]}" fastboot flash rootfs "$TMP_FB_DIR/rootfs.img"
    echo "[4/4] Done!"
    if [ "$NO_REBOOT" = "0" ]; then
        "${SUDO[@]}" fastboot reboot
    fi
    exit 0
fi

list_usb_disks() { lsblk -dnpo NAME,TRAN,TYPE 2>/dev/null | awk '$2=="usb" && $3=="disk"{print $1}' | sort; }

if [ "$USE_UMS" = "1" ]; then
    BEFORE="$(list_usb_disks || true)"
    if [ "$DRY_RUN" = "1" ]; then
        if [ "$NO_FEL" = "0" ]; then
            echo "+ $TOOLS_DIR/fel-boot.sh --only-uboot && uart: ums 0 mmc 1"
        else
            echo "+ uart: ums 0 mmc 1"
        fi
        DEV="/dev/sdX"
    else
        if [ "$NO_FEL" = "0" ]; then
            "$TOOLS_DIR/fel-boot.sh" --only-uboot
        fi
        require_uart
        python3 "$UART_BRIDGE" send "" --sock "$UART_SOCK" --wait 8 --expect "=> " >/dev/null || true
        python3 "$UART_BRIDGE" send "ums 0 mmc 1" --sock "$UART_SOCK" --wait 2 || true
        UMS_STARTED=1
        if [ -z "$DEV" ]; then
            DEADLINE=$(( $(date +%s) + WAIT_SEC ))
            while [ "$(date +%s)" -lt "$DEADLINE" ]; do
                NEW="$(comm -13 <(printf '%s\n' "$BEFORE") <(list_usb_disks || true) | sed '/^$/d' || true)"
                if [ -n "$NEW" ]; then
                    [ "$(printf '%s\n' "$NEW" | wc -l)" -eq 1 ] || { echo "ERROR: Multiple USB disks found: $NEW" >&2; exit 1; }
                    DEV="$NEW"; break
                fi
                sleep 1
            done
            [ -n "$DEV" ] || { echo "ERROR: Timed out waiting for UMS disk." >&2; exit 1; }
        fi
    fi
fi

if [ "$DRY_RUN" = "0" ]; then
    test -b "$DEV" || { echo "ERROR: Not a block device: $DEV" >&2; exit 1; }
    ROOT_SRC="$(findmnt -no SOURCE / 2>/dev/null || true)"
    [ -n "$ROOT_SRC" ] && [[ "$ROOT_SRC" == "${DEV}"* ]] && { echo "ERROR: Refusing to flash root disk: $DEV" >&2; exit 1; }
    [ "$(stat -c%s "$IMG")" -le "$("${SUDO[@]}" blockdev --getsize64 "$DEV")" ] || { echo "ERROR: Image larger than $DEV" >&2; exit 1; }
    for p in $(lsblk -lnpo NAME "$DEV" | tail -n +2); do
        findmnt -no TARGET "$p" >/dev/null 2>&1 && "${SUDO[@]}" umount "$p"
    done
    if [ "$ASSUME_YES" = "0" ]; then
        lsblk -o NAME,SIZE,TRAN,MODEL "$DEV"
        read -r -p "OVERWRITE $DEV with $IMG? Type 'yes': " ANS
        [ "$ANS" = "yes" ] || { echo "Aborted."; exit 1; }
    fi
fi

echo "Flashing $IMG -> $DEV ..."
if [ "$DRY_RUN" = "1" ]; then
    echo "+ dd if=$IMG of=$DEV bs=4M conv=fsync status=progress && sync && sfdisk -l $DEV"
    exit 0
fi
"${SUDO[@]}" dd if="$IMG" of="$DEV" bs=4M conv=fsync status=progress
sync
"${SUDO[@]}" sfdisk -l "$DEV"
[ "$UMS_STARTED" = "1" ] && [ -S "$UART_SOCK" ] && python3 "$UART_BRIDGE" send $'\x03' --raw --sock "$UART_SOCK" --wait 2 --expect "=> " >/dev/null || true
echo "Done!"
