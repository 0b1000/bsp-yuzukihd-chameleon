# YuzukiHD Chameleon BSP (Allwinner H616/H618)

Mainline BSP for the Allwinner H616/H618 **YuzukiHD Chameleon** board: TF-A, U-Boot, Linux `v7.3.11` (with in-tree XR829 SDIO Wi-Fi driver), Debian `trixie` arm64 image builder, and eMMC/UART tools.

## Repositories

| Component | Repository | Branch | Upstream Base |
| --- | --- | --- | --- |
| BSP | `0b1000/bsp-yuzukihd-chameleon` | `main` | — |
| Linux (with XR829) | [`0b1000/linux-yuzukihd-chameleon`](https://github.com/0b1000/linux-yuzukihd-chameleon) | `yuzukihd-chameleon/7.3` | `base-v7.3.11` (`v7.3.11`) |
| U-Boot | [`0b1000/u-boot-yuzukihd-chameleon`](https://github.com/0b1000/u-boot-yuzukihd-chameleon) | `yuzukihd-chameleon/2026.10` | `base-v2026.10` (`v2026.10`) |
| TF-A | [`ARM-software/arm-trusted-firmware`](https://github.com/ARM-software/arm-trusted-firmware) | `v2.16.0` | — |

Both `linux-yuzukihd-chameleon` and `u-boot-yuzukihd-chameleon` follow a re-rooted single-commit upstream base snapshot (`base-*`) layout for clean upgrades and compact history.

## Repository Layout

```text
.
├── build.sh      # Top-level CLI entrypoint
├── configs/      # Kernel and U-Boot config fragments
├── firmware/     # Board firmware blobs (XR829)
├── overlay/      # Static Debian rootfs overlay files
├── scripts/      # Build subcommands (build/) and host/device tools (tools/)
├── src/          # Source trees (git-ignored, auto-fetched)
├── work/         # Build cache (git-ignored)
└── out/          # Build artifacts (git-ignored)
```

## Environment Setup

Tested on Ubuntu 22.04+ / Debian 12+ (`x86_64` or `aarch64` host).

### 1. Install Host Packages

```bash
sudo apt-get update
sudo apt-get install -y \
    git build-essential gcc-aarch64-linux-gnu \
    flex bison bc device-tree-compiler \
    libssl-dev libelf-dev libncurses-dev libgnutls28-dev pkg-config \
    u-boot-tools debootstrap e2fsprogs dosfstools fdisk tar \
    python3 python3-dev python3-setuptools python3-pyelftools swig \
    python3-serial fastboot
```

On non-`aarch64` hosts (e.g., `x86_64`), also install QEMU user-mode emulation:

```bash
sudo apt-get install -y qemu-user-static binfmt-support
```

> - `fastboot` is needed for `./build.sh flash --fastboot`.
> - `python3-serial` is only needed for `./build.sh uart`.

### 2. Install `sunxi-fel` (Build From Source Recommended)

Distro packages (such as Ubuntu 22.04's `1.4.2+git20220212`) are outdated for H616. Building `sunxi-tools` from source is recommended:

```bash
sudo apt-get install -y libusb-1.0-0-dev zlib1g-dev
git clone --depth 1 https://github.com/linux-sunxi/sunxi-tools.git /tmp/sunxi-tools
make -C /tmp/sunxi-tools -j"$(nproc)" sunxi-fel
install -Dm755 /tmp/sunxi-tools/sunxi-fel ~/.local/bin/sunxi-fel
rm -rf /tmp/sunxi-tools
```

Make sure `~/.local/bin` is in your `PATH`.

### 3. Fetch Sources & Optional Serial Permissions

```bash
./build.sh fetch          # Clones TF-A (v2.16.0), U-Boot (yuzukihd-chameleon/2026.10), Linux (yuzukihd-chameleon/7.3)

# Optional: non-root serial port access (re-login to take effect)
sudo usermod -aG dialout "$USER"
```

### 4. Docker / GitHub Actions Build

```bash
docker build --build-arg UID="$(id -u)" --build-arg GID="$(id -g)" -t chameleon-bsp .
docker run --rm --user "$(id -u):$(id -g)" -e HOME=/tmp -v "$PWD:/work" \
    chameleon-bsp bash -lc './build.sh fetch && ./build.sh all'
```

GitHub Actions follows a two-workflow setup:
- `.github/workflows/docker.yml`: builds and pushes the build image to GHCR (`:latest` and `:sha-<commit>`) when `Dockerfile` / `.dockerignore` / `docker.yml` change.
- `.github/workflows/build.yml`: manual (`workflow_dispatch`) only; pulls the GHCR image (falling back to local build), builds TF-A/U-Boot/Linux and Debian `trixie` arm64 images, stages `yuzukihd-chameleon-boot.tar.xz`, `yuzukihd-chameleon-debian-trixie-arm64.img.xz`, `...-rootfs.tar.gz`, and `SHA256SUMS.txt`, uploads Actions artifacts, and updates the `latest` GitHub Release.

## Common Commands

```bash
# Build
./build.sh all                        # Fetches missing repos, builds TF-A/U-Boot/Linux, updates out/
./build.sh --reconfig kernel collect  # Re-apply kernel defconfig/fragment
./build.sh debian                     # Build Debian trixie arm64 rootfs & eMMC image (requires sudo)
./build.sh debian --pack-only         # Reuse work/debian/rootfs, reinstall modules/fw, repack
./build.sh debian --tar-only          # Generate out/yuzukihd-chameleon-debian-trixie-arm64-rootfs.tar.gz only

# Boot & Flash
./build.sh fel [--only-uboot] [--no-boot] [--dry-run]
./build.sh flash --fastboot           # FEL -> fastboot U-Boot@256KiB + gpt/boot/rootfs (~10 MB/s)
./build.sh flash --ums                # FEL -> ums 0 mmc 1 -> dd + GPT check (~11.7 MB/s)
./build.sh flash --fastboot --no-fel  # Reuse already-running U-Boot (also works with --ums)
./build.sh flash --dev /dev/sdX       # Write directly to a block device

# UART Bridge & Offline File Transfer
./build.sh uart serve --port /dev/ttyACM0 --baud 115200
./build.sh uart watch
./build.sh uart shell                 # Ctrl-] to detach; --takeover supported
./build.sh uart send "uname -a"
./build.sh uart put local /tmp/f --fast-baud 1500000
./build.sh uart get /tmp/f local --fast-baud 1500000
```

## Flashing Guide

### 1. Enter FEL Mode (for USB Boot / First-Time eMMC Flash)

- **Hardware**: hold the board's `FEL` button (or short the FEL pads) while plugging in USB OTG / resetting.
- **Software (from running U-Boot)**: type `fel`.
- **Software (from running Debian)**: run `/usr/local/sbin/reboot-fel`.

Verify the device appears as Allwinner FEL (`1f3a:efe8`) via `lsusb`.

### 2. Flash Full eMMC Image (`mmc2` / U-Boot `mmc 1`)

Keep one terminal running `./build.sh uart serve --port /dev/ttyACM0 --baud 115200` for `[--fastboot | --ums]` modes:

```bash
# Fastboot mode (~10 MB/s, writes U-Boot @ 256 KiB and flashes gpt/boot/rootfs)
./build.sh flash --fastboot

# U-Boot UMS mode (~11.7 MB/s, exposes eMMC as USB mass storage)
./build.sh flash --ums

# Reuse an already-running U-Boot prompt (skip FEL upload; works with --fastboot or --ums)
./build.sh flash --fastboot --no-fel

# Flash directly to a block device (SD card / USB reader / already-mounted UMS)
./build.sh flash --dev /dev/sdX

# Flash a Release archive without a BSP checkout (replace /dev/sdX!)
# For onboard eMMC (mmc2, soldered): extract u-boot-sunxi-with-spl.bin from
# yuzukihd-chameleon-boot.tar.xz, run `sunxi-fel -v -p uboot u-boot-sunxi-with-spl.bin`,
# then enter `ums 0 mmc 1` in U-Boot before running dd below.
# (TF/SD boot on mmc0 is structurally compatible but unverified on hardware.
#  Do not attach both a TF card and eMMC flashed with the same image due to shared PARTUUID/LABEL.)
sha256sum -c SHA256SUMS.txt
xz -dc yuzukihd-chameleon-debian-trixie-arm64.img.xz \
    | sudo dd of=/dev/sdX bs=4M status=progress conv=fsync
```

> On WSL2, forward USB device `1f3a:1010` (Fastboot/UMS) or `1f3a:efe8` (FEL) via `usbipd`.

### 3. Safe RAM Boot (Without Touching eMMC)

```bash
./build.sh fel                 # Uses out/u-boot-sunxi-with-spl.bin, Image.gz, DTB (ephemeral RAM script)
# Or standalone from yuzukihd-chameleon-boot.tar.xz:
tar -xf yuzukihd-chameleon-boot.tar.xz && cd yuzukihd-chameleon-boot
sha256sum -c SHA256SUMS
sunxi-fel -v -p uboot u-boot-sunxi-with-spl.bin \
    write 0x44000000 Image.gz \
    write 0x4fa00000 sun50i-h618-yuzukihd-chameleon.dtb
# At U-Boot prompt:
#   setenv bootargs "console=ttyS0,115200 earlycon=uart8250,mmio32,0x05000000 root=PARTUUID=61600000-0000-4000-8000-000000000002 rootfstype=ext4 rw rootwait loglevel=5"
#   unzip 0x44000000 ${kernel_addr_r} && booti ${kernel_addr_r} - ${fdt_addr_r}
```

### 4. Online Kernel & Module Update (No Full Reflash)

`/boot` is a standalone FAT32 partition (`LABEL=BOOT`). Back up existing files first, copy new `Image.gz` and `sun50i-h618-yuzukihd-chameleon.dtb` to `/boot/`, install `/lib/modules/<kver>/`, run `depmod -a <kver> && sync`, and reboot.

## Debian GPT Image (`out/yuzukihd-chameleon-debian-trixie-arm64.img`)

- **Default accounts**: `root` / `root` and `debian` / `debian` (`sudo` group; `ttyS0 @ 115200`, timezone `Asia/Shanghai`, locale `en_US.UTF-8`).
- **Pre-installed tools**: `systemd-networkd`, `systemd-resolved`, `systemd-timesyncd`, `openssh-server`, `sudo`, `vim`, `nano`, `curl`, `wget`, `htop`, `tmux`, `usbutils`, `file`, `lrzsz`, `iw`, `wpasupplicant`, `wireless-regdb`, `rfkill`.
- **First-boot resize**: one-shot `resize-rootfs.service` expands partition 2 and ext4 to fill the eMMC, then disables itself.
- **Software FEL**: run `fel` at the U-Boot prompt or `/usr/local/sbin/reboot-fel` in Debian (writes `0x5aa5a55a` LE to H616 RTC `0x07000108`).
- **GPT layout** (default `1536 MiB`, root mounted by fixed `PARTUUID`):
  - Sector `512` (`256 KiB`): `u-boot-sunxi-with-spl.bin`
  - Partition 1 `boot` (FAT32, `LABEL=BOOT`, `4..68 MiB`): `Image.gz`, `sun50i-h618-yuzukihd-chameleon.dtb`, `extlinux/extlinux.conf`
  - Partition 2 `rootfs` (ext4, `LABEL=ROOTFS`, `68 MiB..end`): Debian `trixie` arm64

## XR829 Wi-Fi Driver

The standalone `mac80211` SDIO driver (`xr829.ko`, `W=1` zero warnings, `TAINT=0`) lives in-tree inside [`0b1000/linux-yuzukihd-chameleon`](https://github.com/0b1000/linux-yuzukihd-chameleon) (`drivers/net/wireless/xradio/`), supporting the 40 MHz crystal SDD, `PG12` OOB IRQ, HT20, Block Ack / A-MPDU, WPA2-CCMP, and power save.

## Environment Overrides (`scripts/lib.sh`)

`SRC_DIR`, `WORK_DIR`, `OUT_DIR`, `BOARD_NAME`, `IMAGE_PREFIX`, `CROSS_COMPILE`, `TFA_REPO`/`TFA_REF`, `TFA_PLAT`, `TFA_DEBUG` (default `0`, i.e. `release`), `TFA_BUILD_TYPE`, `UBOOT_REPO`/`UBOOT_REF`, `UBOOT_DEFCONFIG`, `LINUX_REPO`/`LINUX_REF`, `DTB_NAME`, `GIT_CLONE_DEPTH`, `SUNXI_FEL`, `UART_PORT`, `UART_BAUD`, `UART_SOCK`, `UART_LOG`, `DEBIAN_SUITE`, `DEBIAN_MIRROR`, `DEBIAN_SECURITY_MIRROR`, `DEBIAN_IMG_SIZE_MB`, `DEBIAN_ROOT_PASSWORD`, `DEBIAN_USER`, `DEBIAN_USER_PASSWORD`, `DEBIAN_HOSTNAME`, `DEBIAN_LOCALE`, `DEBIAN_TIMEZONE`, `WIFI_SSID`, `WIFI_PSK`.
