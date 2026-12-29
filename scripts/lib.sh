# Shared environment and helpers for YuzukiHD Chameleon BSP.
# Override any variable before invoking ./build.sh or individual scripts.

export ROOT_DIR="${ROOT_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
export SRC_DIR="${SRC_DIR:-$ROOT_DIR/src}"
export WORK_DIR="${WORK_DIR:-$ROOT_DIR/work}"
export OUT_DIR="${OUT_DIR:-$ROOT_DIR/out}"
export CONFIG_DIR="${CONFIG_DIR:-$ROOT_DIR/configs}"
export OVERLAY_DIR="${OVERLAY_DIR:-$ROOT_DIR/overlay}"
export TOOLS_DIR="${TOOLS_DIR:-$ROOT_DIR/scripts/tools}"

export TFA_DIR="${TFA_DIR:-$SRC_DIR/trusted-firmware-a}"
export UBOOT_DIR="${UBOOT_DIR:-$SRC_DIR/u-boot}"
export LINUX_DIR="${LINUX_DIR:-$SRC_DIR/linux}"

export TFA_REPO="${TFA_REPO:-https://github.com/ARM-software/arm-trusted-firmware.git}"
export TFA_REF="${TFA_REF:-v2.16.0}"
export UBOOT_REPO="${UBOOT_REPO:-https://github.com/0b1000/u-boot-yuzukihd-chameleon.git}"
export UBOOT_REF="${UBOOT_REF:-yuzukihd-chameleon/2026.10}"
export LINUX_REPO="${LINUX_REPO:-https://github.com/0b1000/linux-yuzukihd-chameleon.git}"
export LINUX_REF="${LINUX_REF:-yuzukihd-chameleon/7.3}"
export GIT_CLONE_DEPTH="${GIT_CLONE_DEPTH:-1}"

export CROSS_COMPILE="${CROSS_COMPILE:-aarch64-linux-gnu-}"
export ARCH="${ARCH:-arm64}"
export JOBS="${JOBS:-$(nproc)}"
export SUNXI_FEL="${SUNXI_FEL:-sunxi-fel}"

export BOARD_NAME="${BOARD_NAME:-yuzukihd-chameleon}"
export TFA_PLAT="${TFA_PLAT:-sun50i_h616}"
export TFA_DEBUG="${TFA_DEBUG:-0}"
export TFA_BUILD_TYPE="$([ "$TFA_DEBUG" = "1" ] && echo debug || echo release)"
export UBOOT_DEFCONFIG="${UBOOT_DEFCONFIG:-${BOARD_NAME}_defconfig}"
export DTB_NAME="${DTB_NAME:-allwinner/sun50i-h618-${BOARD_NAME}.dtb}"
export DTB_BASE="$(basename "$DTB_NAME")"

export DEBIAN_SUITE="${DEBIAN_SUITE:-trixie}"
export IMAGE_PREFIX="${IMAGE_PREFIX:-${BOARD_NAME}-debian-${DEBIAN_SUITE}-${ARCH}}"

export ART_BL31="$OUT_DIR/bl31.bin"
export ART_UBOOT_WITH_SPL="$OUT_DIR/u-boot-sunxi-with-spl.bin"
export ART_UBOOT_BIN="$OUT_DIR/u-boot.bin"
export ART_SPL_BIN="$OUT_DIR/sunxi-spl.bin"
export ART_IMAGE="$OUT_DIR/Image"
export ART_IMAGE_GZ="$OUT_DIR/Image.gz"
export ART_DTB="$OUT_DIR/$DTB_BASE"
export ART_BOOT_SCR="$OUT_DIR/boot.scr"
export ART_DEBIAN_TAR="$OUT_DIR/${IMAGE_PREFIX}-rootfs.tar.gz"
export ART_DEBIAN_IMG="$OUT_DIR/${IMAGE_PREFIX}.img"

export DEBIAN_DISK_GUID="${DEBIAN_DISK_GUID:-61600000-0000-4000-8000-000000000000}"
export DEBIAN_BOOT_PARTUUID="${DEBIAN_BOOT_PARTUUID:-61600000-0000-4000-8000-000000000001}"
export DEBIAN_ROOT_PARTUUID="${DEBIAN_ROOT_PARTUUID:-61600000-0000-4000-8000-000000000002}"
export DEBIAN_MIRROR="${DEBIAN_MIRROR:-https://mirrors.cernet.edu.cn/debian}"
export DEBIAN_SECURITY_MIRROR="${DEBIAN_SECURITY_MIRROR:-https://mirrors.cernet.edu.cn/debian-security}"
export DEBIAN_IMG_SIZE_MB="${DEBIAN_IMG_SIZE_MB:-1536}"
export DEBIAN_ROOT_PASSWORD="${DEBIAN_ROOT_PASSWORD:-root}"
export DEBIAN_USER="${DEBIAN_USER:-debian}"
export DEBIAN_USER_PASSWORD="${DEBIAN_USER_PASSWORD:-debian}"
export DEBIAN_HOSTNAME="${DEBIAN_HOSTNAME:-chameleon}"
export DEBIAN_LOCALE="${DEBIAN_LOCALE:-en_US.UTF-8}"
export DEBIAN_TIMEZONE="${DEBIAN_TIMEZONE:-Asia/Shanghai}"
export XR829_FW_DIR="${XR829_FW_DIR:-$ROOT_DIR/firmware/xr829}"

export BL31_ADDR="${BL31_ADDR:-0x40000000}"
export KERNEL_ADDR_R="${KERNEL_ADDR_R:-0x40080000}"
export KERNEL_COMP_ADDR_R="${KERNEL_COMP_ADDR_R:-0x44000000}"
export UBOOT_ADDR="${UBOOT_ADDR:-0x4a000000}"
export FDT_ADDR_R="${FDT_ADDR_R:-0x4fa00000}"
export SCRIPT_ADDR_R="${SCRIPT_ADDR_R:-0x4fc00000}"

if [ -z "${UART_PORT:-}" ]; then
    if [ -e /dev/ttyACM0 ]; then UART_PORT="/dev/ttyACM0"
    elif [ -e /dev/ttyUSB0 ]; then UART_PORT="/dev/ttyUSB0"
    else UART_PORT="/dev/ttyACM0"
    fi
fi
export UART_PORT
export UART_BAUD="${UART_BAUD:-115200}"
export UART_SOCK="${UART_SOCK:-$OUT_DIR/uart.sock}"
export UART_LOG="${UART_LOG:-$OUT_DIR/uart.log}"

require_cmd() {
    local c
    for c in "$@"; do
        command -v "$c" >/dev/null 2>&1 || { echo "ERROR: Missing tool: $c" >&2; exit 1; }
    done
}

ensure_repo() {
    local dir="$1" repo="$2" ref="$3" label="$4"
    [ -d "$dir/.git" ] && return 0
    require_cmd git
    if [ -d "$dir" ] && [ -n "$(ls -A "$dir" 2>/dev/null)" ]; then
        echo "ERROR: $label exists and is not a git repo: $dir" >&2
        exit 1
    fi
    mkdir -p "$(dirname "$dir")"
    echo "==> Fetching $label ($repo @ $ref)"
    local depth_args=()
    [ "${GIT_CLONE_DEPTH:-0}" != "0" ] && depth_args=(--depth "$GIT_CLONE_DEPTH")
    git clone "${depth_args[@]}" --branch "$ref" "$repo" "$dir" 2>/dev/null && return 0
    rm -rf "$dir" && mkdir -p "$dir"
    git -C "$dir" init -q
    git -C "$dir" remote add origin "$repo"
    git -C "$dir" fetch "${depth_args[@]}" origin "$ref"
    git -C "$dir" checkout -q FETCH_HEAD
}

link_if_exists() {
    local src="$1" dst="$2"
    [ -f "$src" ] || { echo "WARN: Missing source: $src" >&2; return 0; }
    ln -sfn "$(realpath --relative-to="$OUT_DIR" "$src")" "$dst"
}
