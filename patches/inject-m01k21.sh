#!/usr/bin/env bash
set -euo pipefail

OPENWRT_DIR="${1:-openwrt}"
REPO_DIR="$(cd "$(dirname "$0")/.." && pwd)"

echo ">>> Injecting MESH+ M01K21 (mesh_mk01k21) target into ${OPENWRT_DIR}"

# 1. Copy DTS
cp -f "${REPO_DIR}/patches/mt7621_mesh_mk01k21.dts" \
      "${OPENWRT_DIR}/target/linux/ramips/dts/mt7621_mesh_mk01k21.dts"

# 2. Add Device/mesh_mk01k21 to mt7621.mk (idempotent)
MT7621_MK="${OPENWRT_DIR}/target/linux/ramips/image/mt7621.mk"
if ! grep -q "define Device/mesh_mk01k21" "${MT7621_MK}"; then
cat <<'EOF' >> "${MT7621_MK}"

define Device/mesh_mk01k21
  $(Device/dsa-migration)
  $(Device/uimage-lzma-loader)
  IMAGE_SIZE := 15936k
  DEVICE_VENDOR := Mesh
  DEVICE_MODEL := M01K21
  DEVICE_VARIANT := 16M
  DEVICE_PACKAGES := kmod-mt7915e kmod-mt7915-firmware kmod-usb3 \
	kmod-usb-serial-option kmod-usb-net-qmi-wwan kmod-usb-net-cdc-mbim
  SUPPORTED_DEVICES += mesh,mk01k21 mk01k21
endef
TARGET_DEVICES += mesh_mk01k21
EOF
fi

# 3. Ensure LAN/WAN board network config in 02_network (idempotent)
NET_FILE="${OPENWRT_DIR}/target/linux/ramips/mt7621/base-files/etc/board.d/02_network"
if ! grep -q "mesh,mk01k21" "${NET_FILE}"; then
  python3 - "${NET_FILE}" <<'PY'
import sys, pathlib
p = pathlib.Path(sys.argv[1])
txt = p.read_text()
anchor = 'ramips_setup_interfaces()\n{\n\tlocal board="$1"\n\n\tcase $board in'
replacement = anchor + '''
\tmesh,mk01k21)
\t\tucidef_set_interfaces_lan_wan "lan1 lan2" "wan"
\t\t;;'''
assert anchor in txt, "Anchor not found in 02_network"
p.write_text(txt.replace(anchor, replacement, 1))
PY
fi

# 4. Patch missing Chinese menu tab translations in luci-app-qmodem-next (idempotent)
python3 - "${OPENWRT_DIR}/feeds/qmodem" <<'PY'
import sys, pathlib
root = pathlib.Path(sys.argv[1])
extra = {
    "NetworkConfiguration": "网络配置",
    "AT Debug": "AT 调试",
    "Advanced Modem Config": "高级模组配置",
    "SMS Messages": "短信管理",
    "QModem Settings": "QModem 设置",
    "SIM Switch": "SIM 卡切换",
    "SMS Forwarder": "短信转发",
    "SIM Card SMS": "SIM 卡短信",
}
for po in root.rglob("zh_Hans/*.po"):
    if "qmodem-next" not in str(po):
        continue
    txt = po.read_text(encoding="utf-8", errors="ignore")
    added = []
    for k, v in extra.items():
        if f'msgid "{k}"' not in txt:
            added.append(f'\nmsgid "{k}"\nmsgstr "{v}"\n')
    if added:
        po.write_text(txt + "".join(added), encoding="utf-8")
        print(f"Patched {len(added)} zh_Hans menu entries in {po}")
PY

# Apply an audited, versioned patch to the pinned QModem source.
git -C "${OPENWRT_DIR}/feeds/qmodem" apply --check "${REPO_DIR}/patches/qmodem-m01k21.patch"
git -C "${OPENWRT_DIR}/feeds/qmodem" apply "${REPO_DIR}/patches/qmodem-m01k21.patch"

# 6b. Patch luci-theme-argon cascade.css so ImmortalWrt 24.10 ui.addNotification Dismiss button fades out and removes cleanly
python3 - "${OPENWRT_DIR}" <<'PY'
import sys, pathlib
root = pathlib.Path(sys.argv[1])
patched = 0
for css in root.rglob("cascade.css"):
    if "luci-theme-argon" not in str(css):
        continue
    txt = css.read_text(encoding="utf-8", errors="ignore")
    if "alert-message.fade-out" in txt:
        patched += 1
        continue
    txt += (
        "\n/* Fix ImmortalWrt 24.10 ui.addNotification Dismiss button in Argon theme */\n"
        ".alert-message { transition: opacity 0.25s ease; }\n"
        ".alert-message.fade-out { opacity: 0; pointer-events: none; }\n"
    )
    css.write_text(txt, encoding="utf-8")
    patched += 1
    print(f"Patched Argon notification fade-out CSS in {css}")
print(f"Argon cascade.css patched count: {patched}")
PY

# 7. Copy custom rootfs overlay files and set executable permissions
mkdir -p "${OPENWRT_DIR}/files"
cp -a "${REPO_DIR}/files/." "${OPENWRT_DIR}/files/"
chmod +x "${OPENWRT_DIR}/files/usr/bin/m01k21-modem-reset"
chmod +x "${OPENWRT_DIR}/files/usr/bin/m01k21-top-led"
chmod +x "${OPENWRT_DIR}/files/usr/bin/m01k21-scan-5g"
chmod +x "${OPENWRT_DIR}/files/etc/init.d/m01k21-top-led"
chmod +x "${OPENWRT_DIR}/files/etc/rc.button/rfkill"
chmod +x "${OPENWRT_DIR}/files/etc/uci-defaults/99-m01k21-defaults"

echo ">>> M01K21 injection complete."
