# MESH+ M01K21 5G CPE — ImmortalWrt 24.10 + QModem 云编译项目

[![Build M01K21 ImmortalWrt + QModem](https://github.com/gongmenghao270-a11y/openwrt-m01k21-qmodem/actions/workflows/build-m01k21.yml/badge.svg)](https://github.com/gongmenghao270-a11y/openwrt-m01k21-qmodem/actions/workflows/build-m01k21.yml)

专为 **MESH+ M01K21（Alwaylink MK01K21 / 鸿启富方案 MT7621 版）5G CPE** 打造的 **ImmortalWrt 24.10（Linux 6.6）+ 全中文 QModem** 完整适配补丁与 GitHub Actions 云编译仓库。

> **v1.0.7 RC7 候选版** 见 [修复与验收方案](docs/v1.0.7.md)。在 RC6 基础上优化极简邻区扫描与锁小区体验：复用 `cell_info` 零额外 AT 开销自动记忆真实驻留小区、按 SIM 隔离内存基站台账（跨切页/重枚举不丢记录）、五级参数自动补齐（实测优先 + 同频补齐秒复制）、首次开启测量 2 秒快速出表且遇 `BUSY`/深扫期间静默保留原列表；界面零新增按钮，默认开启并保持手动智能重搜（冷却 15 秒，未实测同频推断禁写开机锁防幽灵锁）。

> **重要硬件核对提醒**：市面上同模具 5G CPE 存在 MediaTek（MT7621）与 Qualcomm（IPQ）等不同硬件方案。**本仓库仅适用于下方实测规格的 MT7621 + 16MB SPI NOR 机型，切勿盲刷其他硬件方案！**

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

1. **新内核与活跃软件源**：基于 ImmortalWrt `openwrt-24.10`（Linux 6.6），原生使用 `luci-ssl-openssl`，默认同时开启 **HTTP（80）与 HTTPS（443）** 双访问，`opkg` 在线软件包需核对对应系统与内核 ABI。
2. **全中文 QModem（`FUjr/QModem`）**：
   - 集成新版纯 JS 前端 `luci-app-qmodem-next` + `quectel_cm_5G`，补全中文菜单栏翻译；
   - **修复移远 RM500Q-GL 5G 邻区扫描与锁小区**：新增 `/usr/bin/m01k21-scan-5g`（按 `valid_at_ports` 动态反选同模组空闲副 AT 口异步执行 `AT+QSCAN=2,1`，`running` 轮询期间零 AT 打扰主串口，前端自动合并移动/广电双 PLMN 重复邻区）；锁小区支持回读校验、同屏对比“锁定配置 vs 实时驻留小区”、智能按需射频重搜（锁当前同小区零断网；从 4G 锁 5G / 切异小区 / 从 4G 解锁时按需 `CFUN=4→1` 自动拉回 5G SA，不可接入时明确告警回落 4G），并在未启用开机锁且无自定义锁命令时，每次真实 USB 枚举开机自动清除残留 5G 锁（可通过 `uci set qmodem.main.m01k21_auto_clear_5g_lock=0` 关闭）；
   - **修复 16MB SPI NOR（JFFS2）下 `qmodem-smsd` 短信服务崩溃与掉电丢信**：默认将短信 SQLite 数据库路径改为内存盘 `/tmp/qmodem/sms.sqlite3`，并默认关闭自动删除（`sms_auto_delete_from_sim=0`）保留 SIM 卡原件（请注意定期手动清理 SIM 卡短信避免满卡）；
   - **修复跨网 IPv6 回程与 QMAP 接收丢包**：`quectel-CM-M` 添加 IPv6 地址时带上 `noprefixroute` 消除 `wwan0_1` 与 `br-lan` `/64` 竞争路由；`qmi_wwan_q.c` 将接收上限（`≥1500`）与运营商通告发送 MTU 解耦，并先校验子包完整性边界再 `skip_pkt`。
3. **保留原厂分区并自动读取原厂 MAC**：
   - `firmware` 分区严格限定在 `0x50000 ~ 0xfe0000`（`15936 KiB`），不覆盖末尾 `ledeinfo`（`0xfe0000`）与 `reserve`（`0xff0000`）；
   - 通过 Linux 6.6 `nvmem-layout` 自动从 `ledeinfo@0x18` 读取原厂 MAC（LAN 自动为原 MAC，WAN 自动 +1），并从 `factory@0x0` 加载 MT7915D 无线校准 EEPROM。
4. **修复实机 5G 模组 GPIO 控制**：
   - 正确导出实机引脚 `gpio-16`（`5gpower`）、`gpio-8`（`5greset`）、`gpio-7`（`5gfly`），并内置硬件断电重启命令 `/usr/bin/m01k21-modem-reset`（校验同槽新 `devnum` + `cdc-wdm*` + 有效 AT 口 `ATI` 响应，分阶段提示硬件枚举与业务恢复）。
5. **智能常亮状态灯与实体灯光键（取消高频闪烁）**：
   - 内置开机自启服务 `/etc/init.d/m01k21-top-led`（每 15 秒通过 `ubus` 读取 QModem 状态，无串口冲突）：
     - **顶部三色灯**：联网正常 = 蓝灯常亮，拨号/无 IP = 紫灯常亮，断网 = 红灯常亮；
     - **网口上方实体灯光键（`gpio-12`）**：按一下即可一键切换“自动三色状态 / 彻底熄灭（夜间模式）”；
     - **4G / 5G 指示灯**：按当前真实驻留制式点亮对应灯（信号 `RSRP ≥ -100 dBm` 蓝灯常亮，弱信号橙灯常亮）；
     - **Wi-Fi 指示灯**：`link` 常亮，不随数据流量闪烁。
6. **16MB 精简精选插件组合**（镜像尺寸见当次 BUILD_MANIFEST.txt，实际 overlay 余量需在首启后检查）：
   - 流量统计（`luci-app-nlbwmon`，已内置 `net.core.rmem_max=2097152` 与 `netlink_buffer_size=2097152` 2 MiB 对齐，数据存内存盘重启清空）
   - 动态域名 DDNS（含阿里云 / Cloudflare 脚本）
   - 计划重启（`luci-app-autoreboot`）
   - 网页终端（`luci-app-ttyd`）
   - UPnP（`luci-app-upnp`）
   - WireGuard VPN（`luci-proto-wireguard` + `kmod-wireguard`）
   - 多线负载均衡（`luci-app-mwan3`）
   - 网络唤醒（`luci-app-wol`）
   - SQM 智能流控（`luci-app-sqm`）

---

## 三、固件下载与自行云编译

### 方式 1：直接下载预编译稳定版（推荐）
前往本仓库右侧 **[Releases](https://github.com/gongmenghao270-a11y/openwrt-m01k21-qmodem/releases)** 页面，直接下载 `immortalwrt-ramips-mt7621-mesh_mk01k21-squashfs-sysupgrade.bin` 及 `SHA256SUMS.txt` 校验。

### 方式 2：Fork 后自行定制云编译
1. **Fork 本仓库**，按需编辑 `config/m01k21.config` 增减插件（保持最终固件 `≤ 15936 KiB`）。
2. 进入仓库 **Actions → Build M01K21 ImmortalWrt + QModem → Run workflow**（分支选 `openwrt-24.10`）。
3. 约 60 分钟编译完成后，在任务底部 **Artifacts** 下载产物。

---

## 四、从原厂 MESH+ 系统免拆机首次刷入完整流程

> 以下流程适用于**原厂 MESH+（LEDE 17.01 / 1.8.2）系统**。全程**必须使用网线直连 LAN 口**，切勿通过 Wi-Fi 操作。

### 准备工具
- 本仓库 [Releases](https://github.com/gongmenghao270-a11y/openwrt-m01k21-qmodem/releases) 中的 `immortalwrt-ramips-mt7621-mesh_mk01k21-squashfs-sysupgrade.bin`；
- 从 ROOter 社区自动构建目录 [ATurnOfTheNut ROOter Autobuilds](https://www.aturnofthenut.com/autobuilds/) 下载 `M01K21-GO*-AB22.zip`，解压获取配套的 `Factools.exe`、`huawen.ttf`、`Flash-MK01K21.pdf` 与 `uboot.bin`（PandoraBox 恢复版 U-Boot）。  
  *(本仓库仅托管开源配置与补丁，不直接分发闭源工具与第三方 U-Boot 二进制文件。)*

### 步骤 1：免拆机开启临时 Telnet
1. 电脑网线直连路由器 **LAN 口**，确认当前路由器管理 IP（默认通常为 `192.168.100.1` 或 `10.10.0.1`）。
2. 运行 `Factools.exe`（与 `huawen.ttf` 同目录；若弹出内存提示直接点确定跳过）。
3. 按 `Flash-MK01K21.pdf` 说明填入工具解锁密码及路由器当前 IP，**仅点击左下角“开启Telnet”**（切勿点击“开始写码”或“恢复出厂”）。

### 步骤 2：只读核对硬件与分区（防变砖必做）
通过 Telnet 连入路由器（23 端口），先执行只读检查确认硬件完全匹配：
```sh
cat /proc/cpuinfo
cat /proc/mtd
dmesg | grep -iE "spi|nor|nand|gd25|mt7621|mt7915|Creating .* MTD"
```
**必须满足以下全部条件才可继续，否则立即停止**：
- SoC 为 `MediaTek MT7621`，无线为 `MT7915`；
- 闪存为 **16 MB SPI NOR**（如 `gd25q128`）；
- `mtd0` 为 `u-boot` 且大小 `0x00030000`（192 KiB），`factory` 位于 `0x040000`，`firmware` 起始于 `0x050000`。

### 步骤 3：全量备份原厂闪存（必做）
用 `dd` 导出全部 `/dev/mtd0`～`/dev/mtd5`（特别是 `u-boot`、`factory` 无线校准 EEPROM、`ledeinfo` 原厂 MAC 与 `firmware`），传回电脑并做 `sha256sum` 校验妥善保存。

### 步骤 4：刷入 PandoraBox 恢复版 U-Boot（关键步骤，严禁断电）
1. 将 `uboot.bin`（196,608 字节）传至路由器 `/tmp/uboot.bin` 并核对 `sha256sum`。
2. 执行写入并立即回读校验：
   ```sh
   mtd unlock u-boot && mtd write /tmp/uboot.bin u-boot && sha256sum /dev/mtd0
   ```
3. 确认 `/dev/mtd0` 的 SHA256 与 `/tmp/uboot.bin` **完全一致**后再进行下一步。*(刷入后原厂系统不再启动，属于正常现象。)*

### 步骤 5：进入恢复页刷入本仓库固件
1. 将电脑有线网卡临时设为静态 IP：`192.168.1.2`，子网掩码 `255.255.255.0`，网关 `192.168.1.1`。
2. 路由器拔掉电源 → 轻按住底部 **Reset** 复位孔不放 → 插回电源保持 **10 秒以上** 后松开。
3. 浏览器打开 `http://192.168.1.1/index.html`，点击 **恢复**，上传本仓库的 `immortalwrt-ramips-mt7621-mesh_mk01k21-squashfs-sysupgrade.bin`，确认后等待 2～3 分钟自动重启（切勿断电）。
4. 将电脑网卡改回自动获取 IP（DHCP），访问 `http://192.168.1.1/`（`root` 初始空密码，默认 Wi-Fi `ImmortalWrt` 无密码），及时设置后台密码与双频 Wi-Fi。

> **已是 ROOter / 旧版 OpenWrt 用户**：无需重复步骤 1～4，直接在后台 **系统 → 备份与升级** 上传本仓库 `sysupgrade.bin`（**务必取消勾选“保留当前配置”**）即可无缝升级。若此前刷 ROOter 曾覆盖末尾 `ledeinfo` 分区，刷完本固件后可在核实分区名、大小和本机备份后恢复 `ledeinfo` 分区 以恢复硬件级原厂 MAC。

### 常用维护命令（SSH / 网页终端 `ttyd`）
- 硬件断电重启 5G 模组（校验同槽新枚举与 AT 响应，业务通常 50~65 秒恢复）：`m01k21-modem-reset`
- 手动全频段重扫 5G 邻区（按 `valid_at_ports` 动态选空闲副口，90 秒超时，无空闲口自动报忙）：`m01k21-scan-5g`

---

## 五、致谢与开源声明（Credits & Disclaimer）

本项目基于并参考了以下优秀开源项目与社区成果，特此致谢：
- **[ImmortalWrt](https://github.com/immortalwrt/immortalwrt)** & **[OpenWrt](https://github.com/openwrt/openwrt)**：系统底座、内核与构建框架（GPL-2.0）
- **[FUjr/QModem](https://github.com/FUjr/QModem)**：开源 4G/5G 模组管理套件（`qmodem` / `luci-app-qmodem-next`）
- **[ofmodemsandmen/ROOterSource2203](https://github.com/ofmodemsandmen/ROOterSource2203)** & **[ATurnOfTheNut](https://www.aturnofthenut.com/autobuilds/)**：`mesh_mk01k21` 早期硬件引脚、DTS 参考与刷机指引
- **PandoraBox / OpenWrt 社区**：MT7621 恢复版 U-Boot 救砖方案参考

**免责声明**：刷机（尤其是改写 U-Boot）存在变砖风险，操作前请务必核实自身设备硬件规格并做好全分区备份。本仓库仅作技术学习与交流参考，因操作不当造成的设备损坏需自行承担。
