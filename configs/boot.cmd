echo "=== YuzukiHD Chameleon eMMC Debian Boot Script ==="
if test -z "${devtype}"; then setenv devtype mmc; fi
if test -z "${devnum}"; then setenv devnum 1; fi
if test -z "${distro_bootpart}"; then setenv distro_bootpart 1; fi

setenv bootargs "console=ttyS0,115200 earlycon=uart8250,mmio32,0x05000000 root=PARTUUID=61600000-0000-4000-8000-000000000002 rootfstype=ext4 rw rootwait loglevel=5"

echo "Loading kernel and DTB from ${devtype} ${devnum}:${distro_bootpart}..."
load ${devtype} ${devnum}:${distro_bootpart} 0x44000000 Image.gz
load ${devtype} ${devnum}:${distro_bootpart} ${fdt_addr_r} sun50i-h618-yuzukihd-chameleon.dtb
unzip 0x44000000 ${kernel_addr_r}
booti ${kernel_addr_r} - ${fdt_addr_r}
