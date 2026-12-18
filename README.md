# MESH+ M01K21 5G CPE — ImmortalWrt 24.10 + QModem 云编译项目

[![Build M01K21 ImmortalWrt + QModem](https://github.com/gongmenghao270-a11y/openwrt-m01k21-qmodem/actions/workflows/build-m01k21.yml/badge.svg)](https://github.com/gongmenghao270-a11y/openwrt-m01k21-qmodem/actions/workflows/build-m01k21.yml)

专为 **MESH+ M01K21（Alwaylink MK01K21 / 鸿启富方案 MT7621 版）5G CPE** 打造的 **ImmortalWrt 24.10（Linux 6.6）+ 全中文 QModem** 完整适配补丁与 GitHub Actions 云编译仓库。经实机刷机与长期稳定验证，开箱即用。

> **重要硬件核对提醒**：市面上同模具 5G CPE 存在 MediaTek（MT7621）与 Qualcomm（IPQ）等不同方案。**本仓库仅适用于下方实测规格的 MT7621 + 16MB SPI NOR 机型，切勿盲刷其他硬件方案！**

---

## 一、已验证实机硬件规格

| 部件 | 实机规格 |
| :--- | :--- |
| **主控 SoC** | MediaTek MT7621A（双核四线程 MIPS） |
| **运行内存** | 256 MB RAM |
| **闪存芯片** | GigaDevice `gd25q128`（**16 MB SPI NOR**） |
| **无线 Wi-Fi** | MediaTek **MT7915D**（Wi-Fi 6 DBDC，2.4G 2×2 + 5G 2×2，最高 80MHz AX1800） |
| **5G 模组** | 移远 **Quectel RM500Q-GL**（USB 3.0 `5000 Mbps`，QMI / MBIM） |
| **网口布局** | 1× 千兆 WAN + 2× 千兆 LAN（MT7530 DSA） |
| **供电建议** | 标称 **12V 2A**（建议使用足额 `12V 2A` 及以上电源，避免 5G 发射峰值掉压） |

---

## 二、核心特性与实机优化

1. **新内核与活跃软件源**：基于 ImmortalWrt `openwrt-24.10`（Linux 6.6），原生使用 `luci-ssl-openssl`，`opkg` 在线软件源长期可用。
2. **全中文 QModem（`FUjr/QModem`）**：
   - 集成新版纯 JS 前端 `luci-app-qmodem-next` + `quectel_cm_5G`，补全了中文菜单栏翻译；
   - **修复移远 RM500Q-GL 5G 邻区扫描**：新增 `/usr/bin/m01k21-scan-5g`（异步调用 `AT+QSCAN=2,1` 并缓存至 `/tmp/neighborcell_nr`），避免浏览器 XHR 超时与反复断网；
   - 修复了 `quectel.sh` 空值误报 `NR: LOCKED` 以及 4G LTE 邻区 `RSRP/RSRQ` 显示颠倒的小 Bug。
3. **保留原厂分区并自动读取原厂 MAC**：
   - `firmware` 分区严格限定在 `0x50000 ~ 0xfe0000`（`15936 KiB`），不覆盖末尾 `ledeinfo`（`0xfe0000`）与 `reserve`（`0xff0000`）；
   - 通过 Linux 6.6 `nvmem-layout` 自动从 `ledeinfo@0x18` 读取原厂 MAC（LAN 自动为原 MAC，WAN 自动 +1），并从 `factory@0x0` 加载 MT7915D 无线校准 EEPROM。
4. **修复实机 5G 模组 GPIO 控制**：
   - 正确导出实机引脚 `gpio-16`（`5gpower`）、`gpio-8`（`5greset`）、`gpio-7`（`5gfly`），并内置一键硬件断电重启命令 `/usr/bin/m01k21-modem-reset`。
5. **智能常亮状态灯与实体灯光键（取消高频闪烁）**：
   - 内置开机自启服务 `/etc/init.d/m01k21-top-led`（每 15 秒通过 `ubus` 读取 QModem 状态，无串口冲突）：
     - **顶部三色灯**：联网正常 = 蓝灯常亮，拨号/无 IP = 紫灯常亮，断网 = 红灯常亮；
     - **网口上方实体灯光键（`gpio-12`）**：按一下即可一键切换“自动三色状态 / 彻底熄灭（夜间模式）”；
     - **4G / 5G 指示灯**：按当前真实驻留制式点亮对应灯（信号 `RSRP ≥ -100 dBm` 蓝灯常亮，弱信号橙灯常亮）；
     - **Wi-Fi 指示灯**：`link` 常亮，不随数据流量闪烁。
6. **16MB 精简精选插件组合**（实测镜像 `13.06 MiB`，刷完 `/overlay` 仍余约 `2.2 MiB`）：
   - 流量统计（`luci-app-nlbwmon`，已内置 `net.core.rmem_max=1048576` 消除缓冲区报错）
   - 动态域名 DDNS（含阿里云 / Cloudflare 脚本）
   - 计划重启（`luci-app-autoreboot`）
   - 网页终端（`luci-app-ttyd`）
   - UPnP（`luci-app-upnp`）
   - WireGuard VPN（`luci-proto-wireguard` + `kmod-wireguard`）
   - 多线负载均衡（`luci-app-mwan3`）
   - 网络唤醒（`luci-app-wol`）
   - SQM 智能流控（`luci-app-sqm`）

---

## 三、如何云编译或下载使用

### 直接体验 / 自定编译
1. **Fork 本仓库**，按需修改 `config/m01k21.config` 增减插件（注意保持最终固件 `≤ 15936 KiB`）。
2. 进入仓库 **Actions → Build M01K21 ImmortalWrt + QModem → Run workflow**（分支选择 `openwrt-24.10`）。
3. 约 60 分钟编译完成后，在任务底部的 **Artifacts** 下载 `M01K21-ImmortalWrt-QModem-openwrt-24.10.zip`，解压得到 `immortalwrt-ramips-mt7621-mesh_mk01k21-squashfs-sysupgrade.bin`。

### 刷入说明
- **前提**：需先在原厂系统备份全部分区（特别是 `u-boot`、`factory` 无线校准和 `ledeinfo` 原厂 MAC），并已刷入带 Web 恢复页的 MT7621 16MB SPI NOR U-Boot（如 PandoraBox 恢复版 U-Boot）。
- **从 ROOter / 旧版 OpenWrt 升级**：在后台 **系统 → 备份与升级** 上传 `sysupgrade.bin`，**务必取消勾选“保留当前配置”**。
- **通过 PandoraBox 恢复页刷入**：电脑网线接 LAN 口设静态 IP `192.168.1.2/24` → 路由器断电按住底部 Reset 孔插电 10 秒 → 访问 `http://192.168.1.1/index.html` 上传 `sysupgrade.bin` 等待自动重启即可。
- **默认登录**：管理地址 `http://192.168.1.1/`，用户名 `root`，初始为空密码，默认 Wi-Fi 名 `ImmortalWrt`（无密码），首次登录后请及时设置管理密码与 Wi-Fi 密码。

### 常用维护命令（SSH / 网页终端 `ttyd`）
- 硬件断电重启 5G 模组：`m01k21-modem-reset`
- 手动重新全频段扫 5G 邻区（约 25 秒，期间短暂断网）：`m01k21-scan-5g`
