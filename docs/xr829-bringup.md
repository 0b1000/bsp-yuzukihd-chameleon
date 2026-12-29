# XR829 Wi-Fi 驱动移植与当前进展

本文档仅记录 H616/H618 **YuzukiHD Chameleon** 开发板 XR829 SDIO Wi-Fi 驱动的**当前状态、关键硬件参数、常用命令及未解决待办**。已修复问题明细见 `git log` 与 `patches/linux/0001`–`0004`（按上游子系统重排：DT bindings → 驱动 → `MAINTAINERS` → DTS）。

> 最后更新：2026-12-29

---

## 1. 当前状态

- **驱动位置**：`src/linux/drivers/net/wireless/xradio/`（独立 `mac80211` SDIO 驱动，`W=1` 零警告）。
- **当前版本（无 `-dirty`、`TAINT=0`）**：
  - `U-Boot`：`2026.10-00002-g224e031e90c5`（基线 `v2026.10`）
  - `Linux`：`7.3.11-00011-g2e8476e7f977`（基线 `v7.3.11`，`#10 SMP PREEMPT`；源码树与重排后的 `f712e4415` 逐字节一致）
  - 固件：`XR_C09.08.52.75_DBG_02.153 2GHZ HT40 Dec 13 2023 16:20:14`（`ver 8.5272 api 1060 cap 0x8001 bufs 32x1632`）
- **仓库基线**：
  - `src/linux`：`f712e4415`（对应 `patches/linux/0001`–`0004`）
  - `src/u-boot`：`224e031e`
- **功能状态**：

| 模块 / 功能 | 状态 | 当前情况 |
| --- | --- | --- |
| 自动加载 / 固件 / OOB 中断 | 已通过 | `udevd` 自动加载 `xr829.ko`，IRQ 204（`PG12`, `trigger=0x4`） |
| 扫描 / RSSI / 热重载 | 已通过 | 正常负 dBm 扫描，`modprobe -r && modprobe` 稳定恢复，`TAINT=0` |
| WPA2-CCMP / 双栈 DHCP / DNS | 已通过 | `wlan0` 自动取得 IPv4/IPv6 与 `systemd-resolved` DNS |
| SSH 远程调试 | 已通过 | `openssh-server`（`PermitRootLogin yes`，端口 22）已启用 |
| 内核与模块精简 | 已通过 | `413` 个 `.ko`（11 MB），`Image.gz` 7.8 MB，`systemctl --failed` 为 0 |
| 数据面稳定性与吞吐 | 已优化 | 固件 BA/A-MPDU 默认开启（`enable_ba=Y`, `ampdu_num=16` 只读 `0444`），能力对齐 HT20（`0x12c`, `rx_highest=72`）；`ping` 1464B/1472B 均 `0%` 丢包（9.55–12.63 ms，56B 偶发 2% 空口丢包）；16 MiB TCP 峰值 TX **30.16 Mbps** / RX **23.05 Mbps**（2.4 GHz 高干扰轮次可跌至 8–10 Mbps，SCP 315–1839 KB/s）；`RX dropped` 增量 `0.031%`–`0.078%`；近三轮回归均未复现 `0x34` 错误事件 |

- **可联网备份（非必要不重刷 eMMC）**：
  - 宿主机：`out/backup-working-g737918651f97/`
  - 板端：`/boot/Image.gz.bak`（7.9M）、`/boot/sun50i-h618-yuzukihd-chameleon.dtb.bak`（23K）、`/lib/modules/7.3.11-00006-g737918651f97.bak`（532 `.ko` / 18M）

---

## 2. 关键硬件参数与固件

- **晶振为 `40 MHz`**（非 `24 MHz`）：必须使用 `sdd_xr829_40M.bin`（`DPLL 0x000000c1`），仓库默认 `firmware/xr829/sdd_xr829.bin` 已指向该文件。
- **引脚与绑定**：
  - 复位：`PG11`（`mmc-pwrseq-simple`，`GPIO_ACTIVE_LOW`）
  - 32k 时钟：`CLK_OSC32K_FANOUT`（`x32clk_fanout_pin`）
  - OOB 中断：`PG12`（`host-wake`，`IRQ_TYPE_LEVEL_HIGH`）
  - 供电：`reg_dldo1`（与 `mmc0`、`mmc2` 共享）
  - SDIO：`compatible = "xradio,xr829"`（`VID:PID = 0x0A9E:0x2282`）
- **固件 MD5（`firmware/xr829/`）**：
  - `boot_xr829.bin`：`b3eb60de9acd51fbd4ee81eb43bb75c5`
  - `fw_xr829.bin`：`987e09d06c1f8efaec3e45e84533cdc1`
  - `sdd_xr829.bin`（40MHz）：`2f41f58066c0b68b9875c2abc76cfc7b`

---

## 3. 未解决问题与调试线索

- **2.4 GHz 空口误码与偶发 `bcn_miss`**：更换天线后 `fcs_err`/`plcp_err` 下降约 5 倍、`rx bitrate` 升至 MCS5–7，但固件计数器仍见约 15–20% `bcn_miss` 与少量 `rx_dup`，偶发拉低 TCP RX 至 ~8–15 Mbps。
- **偶发 `WSM firmware error event: 0x34`**：大流量压测时 `dmesg` 偶见突发错误事件 `0x34`，未导致断连或崩溃，后续可对照原厂错误处理继续收敛。
- **AP 仅通告 HT20（或未启用 HT40）**：当前连接为 1×1 20 MHz（最大 PHY 72.2 Mbps MCS7 SGI）；若 AP 支持 HT40 且环境干扰低，后续可按 AP HT Operation IE 动态协商 40 MHz。

---

## 4. 待办事项

- [ ] 排查大流量压测偶发的 `WSM firmware error event: 0x34` 与 2.4 GHz 空口 `bcn_miss`（如 PTA/BT 共存 `0xeb` 或 CCA 参数）。
- [ ] 按需支持 HT40 动态协商（取决于 AP 能力与 2.4 GHz 干扰环境）。
- [ ] 蓝牙支持（可选，`uart1` + `fw_xr829_bt_40M.bin`）。
- [ ] 开机自启网络配置（可选）：当前板端 `systemd-networkd.service` 为 `disabled`，重启后需手动启动。
- [ ] 消除 `regulatory.db` 签名提示（可选）：`cfg80211: loaded regulatory.db is malformed or signature is missing/invalid`。

---

## 5. 常用构建与更新命令

```bash
# 改动 src/linux 后提交并同步补丁
git -C src/linux format-patch -o "$PWD/patches/linux" v7.3.11..HEAD

# 重编内核/模块/DTB 与 Debian 镜像（复用已有 rootfs）
./scripts/build.sh kernel collect
./scripts/build_debian.sh --pack-only

# 整盘刷写（仅 rootfs 大改时使用）
# 板端执行 /usr/local/sbin/reboot-fel 后：
./scripts/flash_emmc.sh --fastboot -y
```

### 在线更新内核与模块（不重刷 eMMC）
- 板端 `/boot` 为独立 FAT32 分区（`/dev/mmcblk0p1`），先保留 `*.bak` 与 `/lib/modules/<kver>.bak`，再替换 `/boot/Image.gz`、`/boot/sun50i-h618-yuzukihd-chameleon.dtb`、`/lib/modules/<kver>/`，执行 `depmod -a <kver> && sync` 后重启。
- 当前板端 `systemd-networkd` 为 `disabled`，重启后需手动拉起：
  ```bash
  systemctl start systemd-networkd
  wpa_supplicant -B -i wlan0 -c /etc/wpa_supplicant/wpa_supplicant-wlan0.conf
  ```
