#!/usr/bin/env bash
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib.sh"

DEBIAN_WORK="$WORK_DIR/debian"
ROOTFS_DIR="$DEBIAN_WORK/rootfs"
BOOT_MNT="" ROOT_MNT="" BOOT_LOOP="" ROOT_LOOP="" QEMU_INSTALLED=""
SKIP_DEBOOTSTRAP=0 REBUILD_ROOTFS=0 DO_IMAGE=1
SUDO=()
[ "$(id -u)" -ne 0 ] && SUDO=(sudo)

PACKAGES="systemd-sysv,udev,dbus,kmod,iproute2,iputils-ping,net-tools,iw,wpasupplicant,wireless-regdb,rfkill,ca-certificates,systemd-resolved,systemd-timesyncd,openssh-server,openssh-client,sudo,vim,nano,less,bash-completion,curl,wget,htop,tmux,usbutils,file,lrzsz,tzdata,procps,util-linux,e2fsprogs,dosfstools,parted,mmc-utils,login,passwd,locales"

usage() {
    cat <<EOF
Usage: $(basename "$0") [--rebuild | --pack-only] [--tar-only]

Build Debian $DEBIAN_SUITE arm64 rootfs tarball and GPT eMMC image.
Outputs: out/${IMAGE_PREFIX}-rootfs.tar.gz, out/boot.scr, out/${IMAGE_PREFIX}.img

Options:
  --rebuild      Remove existing rootfs and run debootstrap from scratch
  --pack-only    Reuse existing rootfs (skip debootstrap)
  --tar-only     Build rootfs tarball only (skip GPT eMMC image)

Env overrides:
  DEBIAN_SUITE=$DEBIAN_SUITE  DEBIAN_HOSTNAME=$DEBIAN_HOSTNAME
  DEBIAN_ROOT_PASSWORD=$DEBIAN_ROOT_PASSWORD  DEBIAN_USER=$DEBIAN_USER  DEBIAN_USER_PASSWORD=$DEBIAN_USER_PASSWORD
  DEBIAN_LOCALE=$DEBIAN_LOCALE  DEBIAN_TIMEZONE=$DEBIAN_TIMEZONE  DEBIAN_IMG_SIZE_MB=$DEBIAN_IMG_SIZE_MB
  DEBIAN_MIRROR=$DEBIAN_MIRROR
  WIFI_SSID / WIFI_PSK  (optional wpa_supplicant pre-provisioning)
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        --rebuild)   REBUILD_ROOTFS=1 ;;
        --pack-only) SKIP_DEBOOTSTRAP=1 ;;
        --tar-only)  DO_IMAGE=0 ;;
        -h|--help)   usage; exit 0 ;;
        *) echo "Unknown option: $1" >&2; usage >&2; exit 1 ;;
    esac
    shift
done

cleanup() {
    set +e
    [ -n "$QEMU_INSTALLED" ] && "${SUDO[@]}" rm -f "$QEMU_INSTALLED"
    [ -n "$BOOT_MNT" ] && mountpoint -q "$BOOT_MNT" && "${SUDO[@]}" umount "$BOOT_MNT"
    [ -n "$ROOT_MNT" ] && mountpoint -q "$ROOT_MNT" && "${SUDO[@]}" umount "$ROOT_MNT"
    [ -n "$BOOT_LOOP" ] && "${SUDO[@]}" losetup -d "$BOOT_LOOP"
    [ -n "$ROOT_LOOP" ] && "${SUDO[@]}" losetup -d "$ROOT_LOOP"
    [ -n "$BOOT_MNT" ] && rmdir "$BOOT_MNT" 2>/dev/null
    [ -n "$ROOT_MNT" ] && rmdir "$ROOT_MNT" 2>/dev/null
    return 0
}
trap cleanup EXIT

find_unit() {
    local p
    for p in "/usr/lib/systemd/system/$1" "/lib/systemd/system/$1"; do
        [ -e "$ROOTFS_DIR$p" ] && { printf '%s\n' "$p"; return 0; }
    done
    return 1
}

enable_unit() {
    local unit="$1" target="$2" name="${3:-$1}" path
    path="$(find_unit "$unit")" || return 0
    "${SUDO[@]}" install -d -m 0755 "$ROOTFS_DIR/etc/systemd/system/${target}.wants"
    "${SUDO[@]}" ln -sf "$path" "$ROOTFS_DIR/etc/systemd/system/${target}.wants/$name"
}

require_cmd debootstrap mkfs.ext4 mkfs.vfat sfdisk truncate losetup mkimage tar
for art in "$ART_UBOOT_WITH_SPL" "$ART_IMAGE_GZ" "$ART_DTB"; do
    test -f "$art" || { echo "ERROR: Missing $art (run './build.sh all' first)" >&2; exit 1; }
done

QEMU_STATIC=""
if [ "$(uname -m)" != "aarch64" ]; then
    QEMU_STATIC="$(command -v qemu-aarch64-static)" || { echo "ERROR: qemu-aarch64-static required" >&2; exit 1; }
fi

mkdir -p "$DEBIAN_WORK" "$OUT_DIR"

echo "==> Compiling eMMC boot script -> $ART_BOOT_SCR"
BOOT_CMD="$DEBIAN_WORK/boot.cmd"
cat > "$BOOT_CMD" <<BOOTCMD
echo "=== YuzukiHD Chameleon eMMC Debian Boot Script ==="
if test -z "\${devtype}"; then setenv devtype mmc; fi
if test -z "\${devnum}"; then setenv devnum 1; fi
if test -z "\${distro_bootpart}"; then setenv distro_bootpart 1; fi

setenv bootargs "console=ttyS0,115200 earlycon=uart8250,mmio32,0x05000000 root=PARTUUID=$DEBIAN_ROOT_PARTUUID rootfstype=ext4 rw rootwait loglevel=5 clk_ignore_unused"

echo "Loading kernel and DTB from \${devtype} \${devnum}:\${distro_bootpart}..."
load \${devtype} \${devnum}:\${distro_bootpart} 0x44000000 Image.gz
load \${devtype} \${devnum}:\${distro_bootpart} \${fdt_addr_r} $DTB_BASE
unzip 0x44000000 \${kernel_addr_r}
booti \${kernel_addr_r} - \${fdt_addr_r}
BOOTCMD
mkimage -C none -A arm64 -T script -d "$BOOT_CMD" "$ART_BOOT_SCR"

[ "$REBUILD_ROOTFS" = "1" ] && [ -d "$ROOTFS_DIR" ] && "${SUDO[@]}" rm -rf "$ROOTFS_DIR"
if [ ! -f "$ROOTFS_DIR/etc/debian_version" ] && [ "$SKIP_DEBOOTSTRAP" = "1" ]; then
    echo "ERROR: --pack-only requires existing $ROOTFS_DIR" >&2; exit 1
fi

if [ ! -f "$ROOTFS_DIR/etc/debian_version" ]; then
    echo "==> Running debootstrap ($DEBIAN_SUITE arm64)"
    "${SUDO[@]}" rm -rf "$ROOTFS_DIR" && "${SUDO[@]}" mkdir -p "$ROOTFS_DIR"
    "${SUDO[@]}" debootstrap --arch=arm64 --variant=minbase --include="$PACKAGES" \
        "$DEBIAN_SUITE" "$ROOTFS_DIR" "$DEBIAN_MIRROR"

    if [ -n "$QEMU_STATIC" ]; then
        QEMU_INSTALLED="$ROOTFS_DIR/usr/bin/$(basename "$QEMU_STATIC")"
        "${SUDO[@]}" cp "$QEMU_STATIC" "$QEMU_INSTALLED"
    fi

    echo "==> Configuring Debian system inside chroot"
    "${SUDO[@]}" chroot "$ROOTFS_DIR" /bin/bash -e <<CHROOT_EOF
export DEBIAN_FRONTEND=noninteractive
echo "$DEBIAN_HOSTNAME" > /etc/hostname
printf '127.0.0.1\tlocalhost\n127.0.1.1\t%s\n::1\t\tlocalhost ip6-localhost ip6-loopback\n' "$DEBIAN_HOSTNAME" > /etc/hosts
printf 'LABEL=ROOTFS\t/\text4\tdefaults,noatime,errors=remount-ro\t0\t1\nLABEL=BOOT\t/boot\tvfat\tdefaults,noatime\t0\t2\n' > /etc/fstab
cat > /etc/apt/sources.list <<SOURCES
deb $DEBIAN_MIRROR $DEBIAN_SUITE main contrib non-free-firmware
deb $DEBIAN_MIRROR $DEBIAN_SUITE-updates main contrib non-free-firmware
deb $DEBIAN_SECURITY_MIRROR $DEBIAN_SUITE-security main contrib non-free-firmware
SOURCES

if [ -f /etc/locale.gen ] && grep -qE "^#? ?${DEBIAN_LOCALE} " /etc/locale.gen; then
    sed -i -E "s|^#? ?(${DEBIAN_LOCALE} .*)|\1|" /etc/locale.gen
    locale-gen
    echo "LANG=$DEBIAN_LOCALE" > /etc/locale.conf
fi
if [ -f "/usr/share/zoneinfo/$DEBIAN_TIMEZONE" ]; then
    ln -sf "/usr/share/zoneinfo/$DEBIAN_TIMEZONE" /etc/localtime
    echo "$DEBIAN_TIMEZONE" > /etc/timezone
fi

echo "root:$DEBIAN_ROOT_PASSWORD" | chpasswd
if [ -n "$DEBIAN_USER" ] && [ "$DEBIAN_USER" != "root" ] && ! id "$DEBIAN_USER" >/dev/null 2>&1; then
    G=""
    for g in sudo adm dialout video render netdev; do
        getent group "\$g" >/dev/null 2>&1 && G="\${G:+\$G,}\$g"
    done
    useradd -m -s /bin/bash \${G:+-G "\$G"} "$DEBIAN_USER"
    echo "$DEBIAN_USER:$DEBIAN_USER_PASSWORD" | chpasswd
fi

for svc in systemd-networkd.service systemd-resolved.service systemd-timesyncd.service ssh.service serial-getty@ttyS0.service; do
    systemctl list-unit-files "\$svc" >/dev/null 2>&1 && systemctl enable "\$svc"
done
[ -f /etc/securetty ] && ! grep -qx ttyS0 /etc/securetty && echo ttyS0 >> /etc/securetty

ldconfig
: > /etc/machine-id
chmod 0444 /etc/machine-id
apt-get clean
rm -rf /var/lib/apt/lists/* /tmp/* /var/tmp/*
CHROOT_EOF

    [ -n "$QEMU_INSTALLED" ] && { "${SUDO[@]}" rm -f "$QEMU_INSTALLED"; QEMU_INSTALLED=""; }
else
    echo "==> Reusing rootfs at $ROOTFS_DIR (Debian $(cat "$ROOTFS_DIR/etc/debian_version"))"
fi

echo "==> Applying overlay/ and enabling core services"
"${SUDO[@]}" cp -a --no-preserve=ownership "$OVERLAY_DIR/." "$ROOTFS_DIR/"
"${SUDO[@]}" chmod 0755 "$ROOTFS_DIR/usr/local/sbin/reboot-fel" "$ROOTFS_DIR/usr/local/sbin/resize-rootfs"
enable_unit "serial-getty@.service" "getty.target" "serial-getty@ttyS0.service"
enable_unit "systemd-networkd.service" "multi-user.target"
enable_unit "systemd-resolved.service" "sysinit.target"
enable_unit "systemd-timesyncd.service" "sysinit.target"
enable_unit "ssh.service" "multi-user.target"
"${SUDO[@]}" ln -sf ../resize-rootfs.service "$ROOTFS_DIR/etc/systemd/system/multi-user.target.wants/resize-rootfs.service"

if find_unit "systemd-resolved.service" >/dev/null; then
    "${SUDO[@]}" ln -sf /run/systemd/resolve/stub-resolv.conf "$ROOTFS_DIR/etc/resolv.conf"
fi

if [ -n "${WIFI_SSID:-}" ] && [ -n "${WIFI_PSK:-}" ]; then
    "${SUDO[@]}" install -d -m 0755 "$ROOTFS_DIR/etc/wpa_supplicant"
    "${SUDO[@]}" tee "$ROOTFS_DIR/etc/wpa_supplicant/wpa_supplicant-wlan0.conf" >/dev/null <<WPA_EOF
ctrl_interface=/run/wpa_supplicant
update_config=1
network={
    ssid="$WIFI_SSID"
    psk="$WIFI_PSK"
}
WPA_EOF
    "${SUDO[@]}" chmod 0600 "$ROOTFS_DIR/etc/wpa_supplicant/wpa_supplicant-wlan0.conf"
fi

echo "==> Installing kernel modules and XR829 firmware"
"${SUDO[@]}" rm -rf "$ROOTFS_DIR/lib/modules/"*
"${SUDO[@]}" make -C "$LINUX_DIR" ARCH="$ARCH" CROSS_COMPILE="$CROSS_COMPILE" INSTALL_MOD_PATH="$ROOTFS_DIR" modules_install
"${SUDO[@]}" rm -f "$ROOTFS_DIR/lib/modules/"*/build "$ROOTFS_DIR/lib/modules/"*/source
if command -v depmod >/dev/null 2>&1; then
    for kdir in "$ROOTFS_DIR/lib/modules/"*; do
        [ -d "$kdir" ] && "${SUDO[@]}" depmod -b "$ROOTFS_DIR" "$(basename "$kdir")"
    done
fi
if [ -d "$XR829_FW_DIR" ]; then
    "${SUDO[@]}" install -d -m 0755 "$ROOTFS_DIR/lib/firmware/xr829"
    for fw in boot_xr829.bin fw_xr829.bin sdd_xr829.bin sdd_xr829_24M.bin sdd_xr829_40M.bin; do
        [ -f "$XR829_FW_DIR/$fw" ] && "${SUDO[@]}" install -m 0644 "$XR829_FW_DIR/$fw" "$ROOTFS_DIR/lib/firmware/xr829/$fw"
    done
fi

echo "==> Packing $ART_DEBIAN_TAR"
"${SUDO[@]}" tar -C "$ROOTFS_DIR" --numeric-owner -czf "$ART_DEBIAN_TAR" .
"${SUDO[@]}" chown "$(id -u):$(id -g)" "$ART_DEBIAN_TAR"
[ "$DO_IMAGE" = "0" ] && { ls -lh "$ART_DEBIAN_TAR"; exit 0; }

echo "==> Creating GPT eMMC image ($DEBIAN_IMG_SIZE_MB MiB) -> $ART_DEBIAN_IMG"
rm -f "$ART_DEBIAN_IMG"
truncate -s "${DEBIAN_IMG_SIZE_MB}M" "$ART_DEBIAN_IMG"
sfdisk "$ART_DEBIAN_IMG" <<EOF
label: gpt
label-id: $DEBIAN_DISK_GUID
unit: sectors

start=8192, size=131072, type=C12A7328-F81F-11D2-BA4B-00A0C93EC93B, uuid=$DEBIAN_BOOT_PARTUUID, name="boot"
start=139264, type=0FC63DAF-8483-4772-8E79-3D69D8477DE4, uuid=$DEBIAN_ROOT_PARTUUID, name="rootfs"
EOF
dd if="$ART_UBOOT_WITH_SPL" of="$ART_DEBIAN_IMG" bs=1k seek=256 conv=notrunc status=none

ROOT_SIZE_BYTES=$((DEBIAN_IMG_SIZE_MB * 1024 * 1024 - 139264 * 512 - 65536))
BOOT_LOOP="$("${SUDO[@]}" losetup --show -o $((8192 * 512)) --sizelimit $((131072 * 512)) -f "$ART_DEBIAN_IMG")"
ROOT_LOOP="$("${SUDO[@]}" losetup --show -o $((139264 * 512)) --sizelimit "$ROOT_SIZE_BYTES" -f "$ART_DEBIAN_IMG")"
"${SUDO[@]}" mkfs.vfat -F 32 -n BOOT "$BOOT_LOOP"
"${SUDO[@]}" mkfs.ext4 -F -L ROOTFS "$ROOT_LOOP"

BOOT_MNT="$(mktemp -d)"
ROOT_MNT="$(mktemp -d)"
"${SUDO[@]}" mount "$BOOT_LOOP" "$BOOT_MNT"
"${SUDO[@]}" mount "$ROOT_LOOP" "$ROOT_MNT"

"${SUDO[@]}" cp "$ART_IMAGE_GZ" "$BOOT_MNT/Image.gz"
"${SUDO[@]}" cp "$ART_DTB" "$BOOT_MNT/$DTB_BASE"
"${SUDO[@]}" cp "$ART_BOOT_SCR" "$BOOT_MNT/boot.scr"
"${SUDO[@]}" mkdir -p "$BOOT_MNT/extlinux"
"${SUDO[@]}" tee "$BOOT_MNT/extlinux/extlinux.conf" >/dev/null <<EXTLINUX
default debian
timeout 10

label debian
    kernel /Image.gz
    fdt /$DTB_BASE
    append console=ttyS0,115200 earlycon=uart8250,mmio32,0x05000000 root=PARTUUID=$DEBIAN_ROOT_PARTUUID rootfstype=ext4 rw rootwait loglevel=5 clk_ignore_unused
EXTLINUX

"${SUDO[@]}" tar --numeric-owner -xzf "$ART_DEBIAN_TAR" -C "$ROOT_MNT"
"${SUDO[@]}" sync
ls -lh "$ART_DEBIAN_IMG" "$ART_DEBIAN_TAR" "$ART_BOOT_SCR"
echo "Done! Login: root / $DEBIAN_ROOT_PASSWORD, $DEBIAN_USER / $DEBIAN_USER_PASSWORD (ttyS0 @ 115200)"
