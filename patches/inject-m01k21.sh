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

# 5. Patch QModem vendor/quectel.sh: fix false NR:LOCKED, fix LTE rsrp/rsrq order, add non-blocking 5G QSCAN fallback
python3 - "${OPENWRT_DIR}/feeds/qmodem" <<'PY'
import sys, pathlib
root = pathlib.Path(sys.argv[1])
for qsh in root.rglob("vendor/quectel.sh"):
    txt = qsh.read_text(encoding="utf-8", errors="ignore")
    if "m01k21-scan-5g" in txt:
        continue
    # Fix false LOCKED when empty
    txt = txt.replace(
        'if [ "$lte_lock_status" != "0" ]; then',
        'if [ -n "$lte_lock_status" ] && [ "$lte_lock_status" != "0" ]; then',
        1,
    )
    txt = txt.replace(
        'if [ "$nr_lock_status" != "0" ]; then',
        'if [ -n "$nr_lock_status" ] && [ "$nr_lock_status" != "0" ]; then',
        1,
    )
    # Fix LTE rsrp/rsrq field order ($5=rsrq, $6=rsrp) in get_neighborcell_qualcomm
    old_lte = (
        '                    rsrp=$(echo $line | awk -F\',\' \'{print $5}\')\n'
        '                    rsrq=$(echo $line | awk -F\',\' \'{print $6}\')'
    )
    new_lte = (
        '                    rsrq=$(echo $line | awk -F\',\' \'{print $5}\')\n'
        '                    rsrp=$(echo $line | awk -F\',\' \'{print $6}\')'
    )
    txt = txt.replace(old_lte, new_lte, 1)
    # Add non-blocking 5G NR neighborcell scan fallback right after first "done < /tmp/neighborcell"
    anchor = '    done < /tmp/neighborcell'
    qscan_block = anchor + '''
    if ! grep -q "NR" /tmp/neighborcell 2>/dev/null; then
        if [ ! -s /tmp/neighborcell_nr ] && [ ! -f /tmp/qscan.lock ]; then
            (/usr/bin/m01k21-scan-5g "$at_port" >/dev/null 2>&1 &)
        fi
        if [ -s /tmp/neighborcell_nr ]; then
            while read line; do
                case "$line" in
                    *+QSCAN:*NR5G*)
                        clean=$(echo "$line" | sed "s/.*+QSCAN: //; s/\\r//g")
                        mcc=$(echo "$clean" | awk -F"," '{print $2}')
                        mnc=$(echo "$clean" | awk -F"," '{print $3}')
                        arfcn=$(echo "$clean" | awk -F"," '{print $4}')
                        pci=$(echo "$clean" | awk -F"," '{print $5}')
                        rsrp=$(echo "$clean" | awk -F"," '{print $6}')
                        rsrq=$(echo "$clean" | awk -F"," '{print $7}')
                        band=$(echo "$clean" | awk -F"," '{print $13}')
                        json_select NR
                        json_add_object ""
                        json_add_string "neighbourcell" "NR5G n${band} (${mcc}-${mnc})"
                        json_add_string "arfcn" "$arfcn"
                        json_add_string "pci" "$pci"
                        json_add_string "rsrp" "$rsrp"
                        json_add_string "rsrq" "$rsrq"
                        json_close_object
                        json_select ".."
                        ;;
                esac
            done < /tmp/neighborcell_nr
        fi
    fi'''
    assert anchor in txt, f"Anchor not found in {qsh}"
    txt = txt.replace(anchor, qscan_block, 1)
    qsh.write_text(txt, encoding="utf-8")
    print(f"Patched 5G QSCAN + lock status + LTE RSRP/RSRQ in {qsh}")
PY

# 6. Copy custom rootfs overlay files and set executable permissions
mkdir -p "${OPENWRT_DIR}/files"
cp -a "${REPO_DIR}/files/." "${OPENWRT_DIR}/files/"
chmod +x "${OPENWRT_DIR}/files/usr/bin/m01k21-modem-reset"
chmod +x "${OPENWRT_DIR}/files/usr/bin/m01k21-top-led"
chmod +x "${OPENWRT_DIR}/files/usr/bin/m01k21-scan-5g"
chmod +x "${OPENWRT_DIR}/files/etc/init.d/m01k21-top-led"
chmod +x "${OPENWRT_DIR}/files/etc/rc.button/rfkill"
chmod +x "${OPENWRT_DIR}/files/etc/uci-defaults/99-m01k21-defaults"

echo ">>> M01K21 injection complete."
