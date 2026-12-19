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

# 5. Patch QModem vendor/quectel.sh:
#    - fix false NR:LOCKED when empty
#    - prepend live serving cell (is_serving=1) with exact arfcn/pci/band/scs/rsrp/rsrq
#    - fix LTE rsrp/rsrq field order ($5=rsrq, $6=rsrp)
#    - add non-blocking 5G QSCAN fallback with band & scs fields
python3 - "${OPENWRT_DIR}/feeds/qmodem" <<'PY'
import sys, pathlib
root = pathlib.Path(sys.argv[1])
for qsh in root.rglob("vendor/quectel.sh"):
    txt = qsh.read_text(encoding="utf-8", errors="ignore")
    if "m01k21-scan-5g" in txt:
        continue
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
    # Prepend current serving cell right after lockcell_status json_close_object
    srv_anchor = '        json_add_string "NR" "unlock"\n    fi\n    json_close_object'
    srv_block = srv_anchor + '''
    srv_line=$(cmd_qeng_servingcell "$at_port" 2>/dev/null | grep "+QENG:" | head -n 1 | sed "s/.*+QENG: //; s/\\r//g")
    case "$srv_line" in
        *NR5G-SA*)
            s_mcc=$(echo "$srv_line" | awk -F"," '{gsub(/ /,"",$5); print $5}')
            s_mnc=$(echo "$srv_line" | awk -F"," '{gsub(/ /,"",$6); print $6}')
            s_pci=$(echo "$srv_line" | awk -F"," '{gsub(/ /,"",$8); print $8}')
            s_arfcn=$(echo "$srv_line" | awk -F"," '{gsub(/ /,"",$10); print $10}')
            s_band=$(echo "$srv_line" | awk -F"," '{gsub(/ /,"",$11); print $11}')
            s_rsrp=$(echo "$srv_line" | awk -F"," '{gsub(/ /,"",$13); print $13}')
            s_rsrq=$(echo "$srv_line" | awk -F"," '{gsub(/ /,"",$14); print $14}')
            s_scs=$(echo "$srv_line" | awk -F"," '{gsub(/ /,"",$16); print $16}')
            json_select NR
            json_add_object ""
            json_add_string "is_serving" "1"
            json_add_string "neighbourcell" "NR5G-SA n${s_band} (${s_mcc}-${s_mnc})"
            json_add_string "arfcn" "$s_arfcn"
            json_add_string "pci" "$s_pci"
            json_add_string "band" "$s_band"
            json_add_string "scs" "$s_scs"
            json_add_string "rsrp" "$s_rsrp"
            json_add_string "rsrq" "$s_rsrq"
            json_close_object
            json_select ".."
            ;;
        *"LTE"*)
            s_pci=$(echo "$srv_line" | awk -F"," '{gsub(/ /,"",$8); print $8}')
            s_arfcn=$(echo "$srv_line" | awk -F"," '{gsub(/ /,"",$9); print $9}')
            s_band=$(echo "$srv_line" | awk -F"," '{gsub(/ /,"",$10); print $10}')
            s_rsrp=$(echo "$srv_line" | awk -F"," '{gsub(/ /,"",$14); print $14}')
            s_rsrq=$(echo "$srv_line" | awk -F"," '{gsub(/ /,"",$15); print $15}')
            json_select LTE
            json_add_object ""
            json_add_string "is_serving" "1"
            json_add_string "neighbourcell" "LTE B${s_band}"
            json_add_string "arfcn" "$s_arfcn"
            json_add_string "pci" "$s_pci"
            json_add_string "rsrp" "$s_rsrp"
            json_add_string "rsrq" "$s_rsrq"
            json_close_object
            json_select ".."
            ;;
    esac'''
    assert srv_anchor in txt, f"Serving cell anchor not found in {qsh}"
    txt = txt.replace(srv_anchor, srv_block, 1)

    old_lte = (
        '                    rsrp=$(echo $line | awk -F\',\' \'{print $5}\')\n'
        '                    rsrq=$(echo $line | awk -F\',\' \'{print $6}\')'
    )
    new_lte = (
        '                    rsrq=$(echo $line | awk -F\',\' \'{print $5}\')\n'
        '                    rsrp=$(echo $line | awk -F\',\' \'{print $6}\')'
    )
    txt = txt.replace(old_lte, new_lte, 1)

    anchor = '    done < /tmp/neighborcell'
    qscan_block = anchor + '''
    if ! grep -q "NR" /tmp/neighborcell 2>/dev/null; then
        nr_scanning=0
        if [ ! -s /tmp/neighborcell_nr ]; then
            (/usr/bin/m01k21-scan-5g >/dev/null 2>&1 &)
            nr_scanning=1
        elif [ -f /tmp/qscan.lock ]; then
            old_pid="$(cat /tmp/qscan.lock 2>/dev/null)"
            [ -n "$old_pid" ] && kill -0 "$old_pid" 2>/dev/null && nr_scanning=1
        fi
        json_add_boolean "nr_scanning" "$nr_scanning"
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
                        scs=$(echo "$clean" | awk -F"," '{print $9}')
                        band=$(echo "$clean" | awk -F"," '{print $13}')
                        json_select NR
                        json_add_object ""
                        json_add_string "neighbourcell" "NR5G n${band} (${mcc}-${mnc})"
                        json_add_string "arfcn" "$arfcn"
                        json_add_string "pci" "$pci"
                        json_add_string "band" "$band"
                        json_add_string "scs" "$scs"
                        json_add_string "rsrp" "$rsrp"
                        json_add_string "rsrq" "$rsrq"
                        json_close_object
                        json_select ".."
                        ;;
                esac
            done < /tmp/neighborcell_nr
        fi
    fi'''
    assert anchor in txt, f"Neighborcell anchor not found in {qsh}"
    txt = txt.replace(anchor, qscan_block, 1)
    qsh.write_text(txt, encoding="utf-8")
    print(f"Patched serving cell + 5G QSCAN + lock status + LTE RSRP/RSRQ in {qsh}")
PY

# 6. Patch luci-app-qmodem-next config_advanced.js:
#    - highlight serving cell row (orange "当前" badge + light green background)
#    - format scs (0->15kHz, 1->30kHz, etc.) & auto-fill SCS on Copy click
python3 - "${OPENWRT_DIR}/feeds/qmodem" <<'PY'
import re, sys, pathlib
root = pathlib.Path(sys.argv[1])
patched = 0
for js in root.rglob("config_advanced.js"):
    txt = js.read_text(encoding="utf-8", errors="ignore")
    if "is_serving" in txt:
        continue
    # 1. Highlight serving row
    txt, n1 = re.subn(
        r"var\s+row\s*=\s*E\(\s*'tr'\s*,\s*\{\s*'class'\s*:\s*'tr cbi-section-table-row'\s*\}\s*\)\s*;",
        "var isServing = (cellInfo.is_serving === '1' || cellInfo.is_serving === 1 || cellInfo.is_serving === true);\n"
        "\t\tvar row = E('tr', { 'class': 'tr cbi-section-table-row', 'style': isServing ? 'background-color: #e8f5e9; border-left: 4px solid #2e7d32;' : '' });",
        txt, count=1
    )
    # 2. Prepend orange "当前" badge
    txt, n2 = re.subn(
        r"(var\s+ratCell\s*=\s*E\(\s*'td'\s*,\s*\{\s*'class'\s*:\s*'td cbi-section-table-cell'\s*\}\s*\)\s*;)",
        r"\1\n\t\tif (isServing) { ratCell.appendChild(E('span', { 'class': 'label', 'style': 'padding: 2px 6px; margin-right: 4px; border-radius: 3px; font-weight: bold; background-color: #ff9800; color: white;' }, '当前')); }",
        txt, count=1
    )
    # 3. Skip internal is_serving key & format scs cleanly
    txt, n3 = re.subn(
        r"(for\s*\(\s*var\s+key\s+in\s+cellInfo\s*\)\s*\{)",
        r"\1 if (key === 'is_serving') continue;",
        txt, count=1
    )
    txt, n4 = re.subn(
        r"cellInfo\[key\]\.toString\(\)",
        "(key === 'scs' ? (cellInfo[key].toString() === '0' ? '15kHz' : cellInfo[key].toString() === '1' ? '30kHz' : cellInfo[key].toString() === '2' ? '60kHz' : cellInfo[key].toString() === '3' ? '120kHz' : cellInfo[key].toString()) : cellInfo[key].toString())",
        txt, count=1
    )
    # 4. Auto-fill SCS dropdown on Copy click
    txt, n5 = re.subn(
        r"(inputs\.scsRow\.style\.display\s*=\s*''\s*;)",
        r"\1 if (inputs.scs && cellInfo.scs !== undefined && cellInfo.scs !== '') { inputs.scs.value = cellInfo.scs.toString(); }",
        txt, count=1
    )
    # 5. One-click auto-poll refresh while background 5G scan runs on /dev/ttyUSB3
    txt, n6 = re.subn(
        r"dom\.content\(neighborList,\s*container\);\s*scanButton\.disabled\s*=\s*false;\s*scanButton\.textContent\s*=\s*_\('Scan Neighbor Cells'\);",
        "if (result.nr_scanning) {\n"
        "\t\t\tcontainer.insertBefore(E('div', { 'class': 'alert-message info', 'style': 'margin-bottom:10px;' }, '正在通过副串口后台扫描周边 5G 邻区（约 15~25 秒，不断网），完成后将自动刷新列表...'), container.firstChild);\n"
        "\t\t\tdom.content(neighborList, container);\n"
        "\t\t\tscanButton.disabled = true;\n"
        "\t\t\tscanButton.textContent = '正在后台扫描 5G 邻区...';\n"
        "\t\t\tif ((self._nrPollCount || 0) < 18) {\n"
        "\t\t\t\tself._nrPollCount = (self._nrPollCount || 0) + 1;\n"
        "\t\t\t\tclearTimeout(self._nrPollTimer);\n"
        "\t\t\t\tself._nrPollTimer = setTimeout(function() { self.scanNeighborCell(modem, neighborList, scanButton); }, 5000);\n"
        "\t\t\t} else {\n"
        "\t\t\t\tself._nrPollCount = 0;\n"
        "\t\t\t\tscanButton.disabled = false;\n"
        "\t\t\t\tscanButton.textContent = _('Scan Neighbor Cells');\n"
        "\t\t\t}\n"
        "\t\t} else {\n"
        "\t\t\tself._nrPollCount = 0;\n"
        "\t\t\tdom.content(neighborList, container);\n"
        "\t\t\tscanButton.disabled = false;\n"
        "\t\t\tscanButton.textContent = _('Scan Neighbor Cells');\n"
        "\t\t}",
        txt, count=1
    )
    assert all(n == 1 for n in (n1, n2, n3, n4, n5, n6)), f"JS patch count mismatch in {js}: {(n1, n2, n3, n4, n5, n6)}"
    js.write_text(txt, encoding="utf-8")
    patched += 1
    print(f"Patched serving-cell highlight & full Copy auto-fill in {js}")
assert patched > 0, "config_advanced.js not found in feeds/qmodem"
PY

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
