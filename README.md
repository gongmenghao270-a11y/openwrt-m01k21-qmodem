# MESH+ M01K21 — ImmortalWrt (24.10 / 23.05) + QModem 云编译项目

专为实测验证的 **MESH+ M01K21 5G CPE**（MT7621A + 256MB RAM + `gd25q128` 16MB SPI NOR + MT7915D Wi-Fi 6 + Quectel RM500Q-GL）定制。

## 本套补丁相对 ROOter 22.03 的改进
1. **新内核**：基于 ImmortalWrt `openwrt-24.10`（Linux 6.6，同时支持在 Actions 中切换 `openwrt-23.05`）。
2. **全中文 QModem**：直接集成 `FUjr/QModem` 最新纯 JS 界面 `luci-app-qmodem-next` + `quectel_cm_5G`。
3. **修复实机 5G 模组 GPIO**：正确导出实测引脚 `gpio-16`（`5gpower`）、`gpio-8`（`5greset`）、`gpio-7`（`5gfly`），并内置一键硬件断电重启命令 `/usr/bin/m01k21-modem-reset`。
4. **保留原厂分区并自动读取原厂 MAC**：`firmware` 分区严格限定在 `0x50000 ~ 0xfe0000`（`15936 KiB`），不覆盖末尾 `ledeinfo`（`0xfe0000`）和 `reserve`（`0xff0000`），通过 `nvmem-layout` 自动从 `ledeinfo@0x18` 读取原厂 MAC（`58:48:49:60:33:B9`）。
5. **无缝刷入**：保留 `SUPPORTED_DEVICES += mesh,mk01k21 mk01k21`，可直接从当前 ROOter 后台 **系统 → 备份与升级** 刷入（取消勾选“保留配置”），也可通过 PandoraBox 恢复页刷入。

## 如何使用 GitHub Actions 云编译（3 步）
1. 在 GitHub 新建一个仓库（公开或私有均可），将本目录全部文件推送上去。
2. 打开仓库的 **Actions** 页面 → 左侧选择 **Build M01K21 ImmortalWrt + QModem** → 点击右上角 **Run workflow**（默认 `openwrt-24.10`）。
3. 等待约 40～60 分钟编译完成，在任务底部的 **Artifacts** 中下载 `M01K21-ImmortalWrt-QModem-*.zip`，解压得到 `openwrt-ramips-mt7621-mesh_mk01k21-squashfs-sysupgrade.bin` 即可刷入。
