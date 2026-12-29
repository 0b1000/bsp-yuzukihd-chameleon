Rolling build for **YuzukiHD Chameleon** (Allwinner H616/H618).

- **Build**: `__STAMP__` UTC (`__SHA__`)
- **Checksums**: `SHA256SUMS.txt`

### Release Assets

- `yuzukihd-chameleon-debian-trixie-arm64.img.xz`: bootable GPT image (`u-boot-sunxi-with-spl.bin` @ `256 KiB` + FAT32 `BOOT` + ext4 `ROOTFS`)
- `yuzukihd-chameleon-boot.tar.xz`: standalone boot bundle (`bl31.bin`, `sunxi-spl.bin`, `u-boot.bin`, `u-boot-sunxi-with-spl.bin`, `Image.gz`, `sun50i-h618-yuzukihd-chameleon.dtb`, inner `SHA256SUMS`)
- `yuzukihd-chameleon-debian-trixie-arm64-rootfs.tar.gz`: Debian `trixie` arm64 rootfs tarball

> **Target storage note**: Hardware-verified on **onboard soldered eMMC (`mmc2`)**. Structurally compatible with TF/SD cards (`mmc0`, same H616 `256 KiB` high-boot offset and `PARTUUID` mount), but **TF/SD boot has not yet been hardware-verified**. Do not insert a TF card and eMMC flashed with the same image at the same time (duplicate `PARTUUID` / `LABEL`).

### Verify Checksums

- **Linux / macOS**: `sha256sum -c SHA256SUMS.txt`
- **Windows (PowerShell)**: `Get-FileHash <file> -Algorithm SHA256` and compare against `SHA256SUMS.txt`

### Flashing

#### Onboard eMMC (`mmc2`, soldered)

Because the eMMC is soldered on-board, write it via USB FEL + UMS/Fastboot (only `sunxi-fel` is needed to load U-Boot into RAM):

1. Hold the board's `FEL` button while plugging in USB OTG (shows up as `1f3a:efe8`).
2. Extract `yuzukihd-chameleon-boot.tar.xz` and boot U-Boot into RAM:
   ```bash
   sunxi-fel -v -p uboot u-boot-sunxi-with-spl.bin
   ```
3. At the U-Boot serial prompt (`115200 8N1`), expose eMMC as a USB disk:
   ```text
   ums 0 mmc 1
   ```
4. Write `yuzukihd-chameleon-debian-trixie-arm64.img.xz` to the exposed USB disk using **BalenaEtcher**, **Raspberry Pi Imager** (Use custom), **Rufus**, or `dd` (replace `/dev/sdX`!):
   ```bash
   xz -dc yuzukihd-chameleon-debian-trixie-arm64.img.xz \
       | sudo dd of=/dev/sdX bs=4M status=progress conv=fsync
   sync
   ```
5. Press `Ctrl-C` in U-Boot and reset the board.

*(With a BSP checkout, you can automate this with `./build.sh flash --fastboot` or `./build.sh flash --ums` — see the [Flashing Guide](https://github.com/0b1000/bsp-yuzukihd-chameleon#flashing-guide).)*

#### TF / SD Card (`mmc0`, unverified on hardware)

Write `yuzukihd-chameleon-debian-trixie-arm64.img.xz` directly to the card with **BalenaEtcher**, **Raspberry Pi Imager**, **Rufus**, or `dd`.

#### Safe RAM Boot Only (`sunxi-fel`, does not touch eMMC)

```bash
tar -xf yuzukihd-chameleon-boot.tar.xz && cd yuzukihd-chameleon-boot
sha256sum -c SHA256SUMS
sunxi-fel -v -p uboot u-boot-sunxi-with-spl.bin \
    write 0x44000000 Image.gz \
    write 0x4fa00000 sun50i-h618-yuzukihd-chameleon.dtb
# Then at the U-Boot serial prompt:
#   setenv bootargs "console=ttyS0,115200 earlycon=uart8250,mmio32,0x05000000 root=PARTUUID=61600000-0000-4000-8000-000000000002 rootfstype=ext4 rw rootwait loglevel=5"
#   unzip 0x44000000 ${kernel_addr_r} && booti ${kernel_addr_r} - ${fdt_addr_r}
```

### First Boot

- **Serial console**: `115200 8N1` (`ttyS0`)
- **Default login**: `root` / `root` and `debian` / `debian` (`sudo`)
- **Auto-resize**: root partition and ext4 expand to fill the target storage automatically on first boot.
- **SSH & DNS**: `openssh-server`, `systemd-networkd`, `systemd-resolved`, and `systemd-timesyncd` are enabled by default.
