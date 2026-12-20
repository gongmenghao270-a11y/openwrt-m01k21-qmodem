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
        elif [ -f /tmp/qscan.lock.d/pid ]; then
            old_pid="$(cat /tmp/qscan.lock.d/pid 2>/dev/null)"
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
    # 5e. Lockcell readback verification + boot hook guard in lockcell_qualcomm (v1.0.6)
    lock_fn_old = (
        'lockcell_qualcomm(){\n'
        '    if [ -z "$pci" ] && [ -z "$arfcn" ]; then\n'
        '        res1=$(cmd_qnwlock_unlock "$at_port" "common/5g")\n'
        '        res2=$(cmd_qnwlock_unlock "$at_port" "common/4g")\n'
        '        res=$res1,$res2\n'
        '        qmodem_lockcell_boot_hook_clear "$config_section"\n'
        '    else\n'
        '        lock4g="AT+QNWLOCK=\\"common/4g\\",1,$arfcn,$pci"\n'
        '        locknr="AT+QNWLOCK=\\"common/5g\\",$pci,$arfcn,$(get_scs $scs),$band"\n'
        '        if [ $rat = "1" ]; then\n'
        '            lockcell_boot_cmd="$locknr"\n'
        '            res=$(cmd_qnwlock_set "$at_port" "common/5g" "$pci,$arfcn,$(get_scs $scs),$band")\n'
        '        else\n'
        '            lockcell_boot_cmd="$lock4g"\n'
        '            res=$(cmd_qnwlock_set "$at_port" "common/4g" "1,$arfcn,$pci")\n'
        '        fi\n'
        '        qmodem_lockcell_boot_hook_sync "$config_section" "$en_boot_hook" "$lockcell_boot_cmd"\n'
        '    fi'
    )
    lock_fn_new = (
        'lockcell_qualcomm(){\n'
        '    if [ -z "$pci" ] && [ -z "$arfcn" ]; then\n'
        '        res1=$(cmd_qnwlock_unlock "$at_port" "common/5g")\n'
        '        res2=$(cmd_qnwlock_unlock "$at_port" "common/4g")\n'
        '        res=$res1,$res2\n'
        '        qmodem_lockcell_boot_hook_clear "$config_section"\n'
        '        sleep 1\n'
        '        rb5=$(cmd_qnwlock_query "$at_port" "common/5g" | tr -d "\\r")\n'
        '        if ! printf "%s\\n" "$rb5" | grep -qx "OK" || printf "%s\\n" "$rb5" | grep -q "+QNWLOCK: \\"common/5g\\","; then\n'
        '            res="${res},READBACK_MISMATCH"\n'
        '        fi\n'
        '    else\n'
        '        lock4g="AT+QNWLOCK=\\"common/4g\\",1,$arfcn,$pci"\n'
        '        locknr="AT+QNWLOCK=\\"common/5g\\",$pci,$arfcn,$(get_scs $scs),$band"\n'
        '        if [ "$rat" = "1" ]; then\n'
        '            lockcell_boot_cmd="$locknr"\n'
        '            res=$(cmd_qnwlock_set "$at_port" "common/5g" "$pci,$arfcn,$(get_scs $scs),$band")\n'
        '        else\n'
        '            lockcell_boot_cmd="$lock4g"\n'
        '            res=$(cmd_qnwlock_set "$at_port" "common/4g" "1,$arfcn,$pci")\n'
        '        fi\n'
        '        res_clean=$(printf "%s" "$res" | tr -d "\\r")\n'
        '        if printf "%s\\n" "$res_clean" | grep -qx "OK" && ! printf "%s\\n" "$res_clean" | grep -qiE "ERROR|\\+CME ERROR"; then\n'
        '            sleep 1\n'
        '            if [ "$rat" = "1" ]; then\n'
        '                rb=$(cmd_qnwlock_query "$at_port" "common/5g" | tr -d "\\r")\n'
        '                if printf "%s\\n" "$rb" | grep -qx "OK" && printf "%s\\n" "$rb" | grep -q "+QNWLOCK: \\"common/5g\\",$pci,$arfcn,"; then\n'
        '                    qmodem_lockcell_boot_hook_sync "$config_section" "$en_boot_hook" "$lockcell_boot_cmd"\n'
        '                else\n'
        '                    res="${res},READBACK_MISMATCH"\n'
        '                fi\n'
        '            else\n'
        '                rb=$(cmd_qnwlock_query "$at_port" "common/4g" | tr -d "\\r")\n'
        '                if printf "%s\\n" "$rb" | grep -qx "OK" && printf "%s\\n" "$rb" | grep -q ",$arfcn,$pci"; then\n'
        '                    qmodem_lockcell_boot_hook_sync "$config_section" "$en_boot_hook" "$lockcell_boot_cmd"\n'
        '                else\n'
        '                    res="${res},READBACK_MISMATCH"\n'
        '                fi\n'
        '            fi\n'
        '        fi\n'
        '    fi'
    )
    assert lock_fn_old in txt, f"lockcell_qualcomm block not found in {qsh}"
    txt = txt.replace(lock_fn_old, lock_fn_new, 1)
    qsh.write_text(txt, encoding="utf-8")
    print(f"Patched serving cell + 5G QSCAN + lock status + lockcell readback guard in {qsh}")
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
    # 5. One-click auto-poll refresh while background 5G scan runs (also handle empty-list + real lockcell error check)
    txt, n6 = re.subn(
        r"if\s*\(nrCells\.length\s*===\s*0\s*&&\s*lteCells\.length\s*===\s*0\)\s*\{",
        "if (nrCells.length === 0 && lteCells.length === 0 && !result.nr_scanning) {",
        txt, count=1
    )
    txt, n7 = re.subn(
        r"dom\.content\(neighborList,\s*container\);\s*scanButton\.disabled\s*=\s*false;\s*scanButton\.textContent\s*=\s*_\('Scan Neighbor Cells'\);",
        "if (result.nr_scanning) {\n"
        "\t\t\tcontainer.insertBefore(E('div', { 'class': 'alert-message info', 'style': 'margin-bottom:10px;' }, '正在后台扫描周边 5G 邻区（约 15~25 秒，期间可能短暂影响速率），完成后将自动刷新列表...'), container.firstChild);\n"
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
    # 6. Whitelist AT result in setNeighborCell (unlock & apply): require OK and reject ERROR/Failed/TIMEOUT/BUSY/READBACK_MISMATCH
    txt, n8 = re.subn(
        r"if\s*\(result\)\s*\{\s*ui\.addNotification\(null,\s*E\('p',\s*_\('Cell unlocked successfully'\)\),\s*'success'\);",
        "var _uRaw = JSON.stringify(result || '');\n\t\t\t\t\tif (result && /\\bOK\\b/.test(_uRaw) && !/ERROR|Failed|TIMEOUT|BUSY|READBACK_MISMATCH/i.test(_uRaw)) {\n\t\t\t\t\t\tui.addNotification(null, E('p', _('Cell unlocked successfully')), 'success');",
        txt, count=1
    )
    txt, n9 = re.subn(
        r"if\s*\(result\)\s*\{\s*ui\.addNotification\(null,\s*E\('p',\s*_\('Lock cell configuration applied successfully'\)\),\s*'success'\);",
        "var _lRaw = JSON.stringify(result || '');\n\t\t\t\t\tif (result && /\\bOK\\b/.test(_lRaw) && !/ERROR|Failed|TIMEOUT|BUSY|READBACK_MISMATCH/i.test(_lRaw)) {\n\t\t\t\t\t\tui.addNotification(null, E('p', _('Lock cell configuration applied successfully')), 'success');",
        txt, count=1
    )
    assert all(n == 1 for n in (n1, n2, n3, n4, n5, n6, n7, n8, n9)), f"JS patch count mismatch in {js}: {(n1, n2, n3, n4, n5, n6, n7, n8, n9)}"
    js.write_text(txt, encoding="utf-8")
    patched += 1
    print(f"Patched serving-cell highlight, auto-poll, and lockcell error check in {js}")
assert patched > 0, "config_advanced.js not found in feeds/qmodem"
PY

# 6c. Patch QModem core fixes (v1.0.5):
#     - S1: qmodem_smsd default sms_auto_delete_from_sim = "0" (preserve SIM originals on tmpfs DB)
#     - N1: quectel_CM_5G_M IPv6 address add with noprefixroute (prevent wwan0_1 vs br-lan /64 route conflict)
#     - N2: qmi_wwan_q QMAP RX ceiling >= 1500 decoupled from TX MTU + skip_pkt instead of aborting aggregate frame
#     - R2: modem_dial.sh QMI bounded retry backoff (5->15->30->60s) + dial_log 256 KiB cap
python3 - "${OPENWRT_DIR}/feeds/qmodem" <<'PY'
import re, sys, pathlib
root = pathlib.Path(sys.argv[1])

# S1: qmodem_smsd main.c
smsd_hits = 0
for f in root.rglob("main.c"):
    if "qmodem_smsd" not in str(f):
        continue
    txt = f.read_text(encoding="utf-8", errors="ignore")
    new_txt, n = re.subn(
        r'"sms_auto_delete_from_sim"\s*,\s*"1"',
        '"sms_auto_delete_from_sim", "0"',
        txt, count=1
    )
    assert n == 1, f"S1 sms_auto_delete_from_sim default not found in {f}"
    f.write_text(new_txt, encoding="utf-8")
    smsd_hits += 1
    print(f"Patched S1 (sms_auto_delete_from_sim default=0) in {f}")
assert smsd_hits > 0, "qmodem_smsd/src/main.c not found"

# N1: quectel_CM_5G_M udhcpc.c
cm_hits = 0
for f in root.rglob("udhcpc.c"):
    if "quectel_CM_5G_M" not in str(f):
        continue
    txt = f.read_text(encoding="utf-8", errors="ignore")
    old = 'snprintf(shell_cmd, sizeof(shell_cmd), "ip -%d address add %s/%u dev %s", 6, ip, prefix, ifname);'
    new = 'snprintf(shell_cmd, sizeof(shell_cmd), "ip -%d address add %s/%u dev %s noprefixroute", 6, ip, prefix, ifname);'
    assert old in txt, f"N1 IPv6 address add line not found in {f}"
    f.write_text(txt.replace(old, new, 1), encoding="utf-8")
    cm_hits += 1
    print(f"Patched N1 (IPv6 noprefixroute) in {f}")
assert cm_hits > 0, "quectel_CM_5G_M/src/udhcpc.c not found"

# N2: quectel_QMI_WWAN qmi_wwan_q.c (non-NSS only; verify subpacket length BEFORE rx_mtu_limit skip_pkt)
qmi_hits = 0
for f in root.rglob("qmi_wwan_q.c"):
    if "quectel_QMI_WWAN" not in str(f) or "/nss/" in str(f):
        continue
    txt = f.read_text(encoding="utf-8", errors="ignore")
    new_txt, n = re.subn(
        r'if\s*\(skb_len\s*>\s*qmap_net->mtu\)\s*\{\s*'
        r'dev_info\(dev,\s*"drop skb_len=%x larger than mtu=%d\\n",\s*skb_len,\s*qmap_net->mtu\);\s*'
        r'goto error_pkt;\s*\}\s*'
        r'if\s*\(skb_in->len\s*<\s*\(pkt_len\s*\+\s*hdr_size\)\)\s*\{\s*'
        r'dev_info\(dev,\s*"drop qmap unknow pkt, len=%d, pkt_len=%d\\n",\s*skb_in->len,\s*pkt_len\);\s*'
        r'goto error_pkt;\s*\}',
        lambda _m: (
            'if (skb_in->len < (pkt_len + hdr_size)) {\n'
            '\t\t\tdev_info(dev, "drop qmap unknow pkt, len=%d, pkt_len=%d\\n", skb_in->len, pkt_len);\n'
            '\t\t\tgoto error_pkt;\n'
            '\t\t}\n\n'
            '\t\t{\n'
            '\t\t\tunsigned int rx_mtu_limit = qmap_net->mtu < 1500 ? 1500 : qmap_net->mtu;\n'
            '\t\t\tif (skb_len > rx_mtu_limit) {\n'
            '\t\t\t\tdev_info_ratelimited(dev, "drop skb_len=%u larger than rx_limit=%u (mtu=%d)\\n", skb_len, rx_mtu_limit, qmap_net->mtu);\n'
            '\t\t\t\tgoto skip_pkt;\n'
            '\t\t\t}\n'
            '\t\t}'
        ),
        txt
    )
    assert n == 1, f"N2 qmap_net->mtu + skb_in->len sequence not found uniquely in {f} (n={n})"
    f.write_text(new_txt, encoding="utf-8")
    qmi_hits += 1
    print(f"Patched N2 (boundary-first check + QMAP RX ceiling >= 1500 + skip_pkt) in {f}")
assert qmi_hits == 1, f"Expected 1 non-NSS qmi_wwan_q.c, got {qmi_hits}"

# B (P0 v1.0.6): qmodem-settings apply_one boot residual 5G lock auto-clear
qs_hits = 0
for f in root.rglob("qmodem-settings"):
    if "/usr/sbin/" not in str(f):
        continue
    txt = f.read_text(encoding="utf-8", errors="ignore")
    old_qs = (
        '\tcase "$status" in\n'
        '\t\t1|on|true|yes|enabled)\n'
        '\t\t\tconfig_get delay "$section" lockcell_boot_hook_delay 15\n'
        '\t\t\tcase "$delay" in \'\'|*[!0-9]*) delay=15;; esac\n'
        '\t\t\t[ "$delay" -eq 0 ] || sleep "$delay"\n'
        '\t\t\trenew_lease || degraded=lease_renew_failed\n'
        '\t\t\tconfig_list_foreach "$section" lockcell_boot_hook_at_cmds apply_command\n'
        '\t\t\t;;\n'
        '\tesac'
    )
    new_qs = (
        '\tcase "$status" in\n'
        '\t\t1|on|true|yes|enabled)\n'
        '\t\t\tconfig_get delay "$section" lockcell_boot_hook_delay 15\n'
        '\t\t\tcase "$delay" in \'\'|*[!0-9]*) delay=15;; esac\n'
        '\t\t\t[ "$delay" -eq 0 ] || sleep "$delay"\n'
        '\t\t\trenew_lease || degraded=lease_renew_failed\n'
        '\t\t\t[ "$degraded" = lease_renew_failed ] || config_list_foreach "$section" lockcell_boot_hook_at_cmds apply_command\n'
        '\t\t\t;;\n'
        '\t\t*)\n'
        '\t\t\t# M01K21 v1.0.6: auto-clear residual 5G cell lock once per USB enumeration\n'
        '\t\t\t# Configurable switch: uci set qmodem.main.m01k21_auto_clear_5g_lock=0 to disable\n'
        '\t\t\t_m_en="$(uci -q get qmodem.main.m01k21_auto_clear_5g_lock)"\n'
        '\t\t\t[ -n "$_m_en" ] || _m_en="1"\n'
        '\t\t\t_m_custom="$(uci -q get "qmodem.$section.post_init_at_cmds" 2>/dev/null) $(uci -q get "qmodem.$section.pre_dial_at_cmds" 2>/dev/null)"\n'
        '\t\t\tif [ "$_m_en" = "1" ] && ! printf \'%s\' "$_m_custom" | grep -qi "QNWLOCK"; then\n'
        '\t\t\t\t_m_path="$(uci -q get "qmodem.$section.path" 2>/dev/null)"\n'
        '\t\t\t\t_m_path="${_m_path%/}"\n'
        '\t\t\t\t_m_devnum="$(cat "${_m_path}/devnum" 2>/dev/null)"\n'
        '\t\t\t\tif [ -n "$_m_path" ] && [ -n "$_m_devnum" ]; then\n'
        '\t\t\t\t\t_m_sig="${_m_path}:${_m_devnum}"\n'
        '\t\t\t\t\t_m_st="/var/run/qmodem/m01k21_5g_clear_${section}.state"\n'
        '\t\t\t\t\t_m_tr="/var/run/qmodem/m01k21_5g_clear_${section}.tries"\n'
        '\t\t\t\t\tif [ "$(cat "$_m_st" 2>/dev/null)" != "$_m_sig" ]; then\n'
        '\t\t\t\t\t\t_m_prev="$(cat "$_m_tr" 2>/dev/null)"\n'
        '\t\t\t\t\t\t_m_cnt=0\n'
        '\t\t\t\t\t\tcase "$_m_prev" in "${_m_sig}:"*) _m_cnt="${_m_prev##*:}" ;; esac\n'
        '\t\t\t\t\t\tif [ "$_m_cnt" -lt 2 ]; then\n'
        '\t\t\t\t\t\t\t_m_cnt=$((_m_cnt + 1))\n'
        '\t\t\t\t\t\t\tprintf \'%s:%s\\n\' "$_m_sig" "$_m_cnt" > "$_m_tr"\n'
        '\t\t\t\t\t\t\t_m_q="$(send_at \'AT+QNWLOCK="common/5g"\')" || _m_q=""\n'
        '\t\t\t\t\t\t\t_m_r="$(printf \'%s\' "$_m_q" | jsonfilter -e \'@.response\' 2>/dev/null | tr -d \'\\r\')"\n'
        '\t\t\t\t\t\t\tif printf \'%s\\n\' "$_m_r" | grep -qx "OK" && ! printf \'%s\\n\' "$_m_r" | grep -q \'+QNWLOCK: "common/5g",\'; then\n'
        '\t\t\t\t\t\t\t\tprintf \'%s\\n\' "$_m_sig" > "$_m_st"\n'
        '\t\t\t\t\t\t\telif printf \'%s\\n\' "$_m_r" | grep -q \'+QNWLOCK: "common/5g",\'; then\n'
        '\t\t\t\t\t\t\t\tlogger -t m01k21-lock "Detected residual 5G lock on ${_m_sig}, clearing (attempt ${_m_cnt}/2)"\n'
        '\t\t\t\t\t\t\t\tsend_at \'AT+QNWLOCK="common/5g",0\' >/dev/null 2>&1\n'
        '\t\t\t\t\t\t\t\tsleep 3\n'
        '\t\t\t\t\t\t\t\t_m_q2="$(send_at \'AT+QNWLOCK="common/5g"\')" || _m_q2=""\n'
        '\t\t\t\t\t\t\t\t_m_r2="$(printf \'%s\' "$_m_q2" | jsonfilter -e \'@.response\' 2>/dev/null | tr -d \'\\r\')"\n'
        '\t\t\t\t\t\t\t\tif printf \'%s\\n\' "$_m_r2" | grep -qx "OK" && ! printf \'%s\\n\' "$_m_r2" | grep -q \'+QNWLOCK: "common/5g",\'; then\n'
        '\t\t\t\t\t\t\t\t\tprintf \'%s\\n\' "$_m_sig" > "$_m_st"\n'
        '\t\t\t\t\t\t\t\t\tlogger -t m01k21-lock "Residual 5G lock cleared and verified on ${_m_sig}"\n'
        '\t\t\t\t\t\t\t\telse\n'
        '\t\t\t\t\t\t\t\t\tlogger -t m01k21-lock "Residual 5G lock still present after attempt ${_m_cnt}/2 on ${_m_sig}"\n'
        '\t\t\t\t\t\t\t\tfi\n'
        '\t\t\t\t\t\t\telse\n'
        '\t\t\t\t\t\t\t\tlogger -t m01k21-lock "5G lock query inconclusive on ${_m_sig}, not assuming clear"\n'
        '\t\t\t\t\t\t\tfi\n'
        '\t\t\t\t\t\tfi\n'
        '\t\t\t\t\tfi\n'
        '\t\t\t\tfi\n'
        '\t\t\tfi\n'
        '\t\t\t;;\n'
        '\tesac'
    )
    assert old_qs in txt, f"qmodem-settings lockcell_boot_hook_enabled case not found in {f}"
    f.write_text(txt.replace(old_qs, new_qs, 1), encoding="utf-8")
    qs_hits += 1
    print(f"Patched B (boot residual 5G lock auto-clear + lease renew guard) in {f}")
assert qs_hits == 1, f"Expected 1 qmodem-settings, got {qs_hits}"

# R2: modem_dial.sh QMI bounded backoff + dial_log 256 KiB cap
dial_hits = 0
for f in root.rglob("modem_dial.sh"):
    if "/cmds/" in str(f):
        continue
    txt = f.read_text(encoding="utf-8", errors="ignore")
    old_block = (
        '    cmd_line="$cmd_line -f $log_file"\n'
        '    while true; do\n'
        '        m_debug "dialing: $cmd_line"\n'
        '        $cmd_line &\n'
        '        local cm_pid=$!\n'
        '        echo "$cm_pid" > "${MODEM_RUNDIR}/${modem_config}_dir/$modem_config.pid"\n'
        '        awk \'{print $22}\' "/proc/$cm_pid/stat" > "${MODEM_RUNDIR}/${modem_config}_dir/cm.start"\n'
        '        m_debug "pid: $!"\n'
        '        wait "$cm_pid"\n'
        '        [ "$(cat "$MODEM_RUNDIR/${modem_config}_dir/generation" 2>/dev/null)" = "$QMODEM_GENERATION" ] || return\n'
        '        sleep 5\n'
        '        m_debug "quectel-CM exited, retrying dial"\n'
        '    done'
    )
    new_block = (
        '    cmd_line="$cmd_line -f $log_file"\n'
        '    local retry_wait=5\n'
        '    while true; do\n'
        '        if [ -f "$log_file" ] && [ "$(wc -c < "$log_file" 2>/dev/null || echo 0)" -gt 262144 ]; then\n'
        '            tail -c 131072 "$log_file" > "${log_file}.tmp" 2>/dev/null && mv -f "${log_file}.tmp" "$log_file"\n'
        '        fi\n'
        '        local start_up="$(awk \'{print int($1)}\' /proc/uptime 2>/dev/null || echo 0)"\n'
        '        m_debug "dialing: $cmd_line"\n'
        '        $cmd_line &\n'
        '        local cm_pid=$!\n'
        '        echo "$cm_pid" > "${MODEM_RUNDIR}/${modem_config}_dir/$modem_config.pid"\n'
        '        awk \'{print $22}\' "/proc/$cm_pid/stat" > "${MODEM_RUNDIR}/${modem_config}_dir/cm.start"\n'
        '        m_debug "pid: $!"\n'
        '        wait "$cm_pid"\n'
        '        [ "$(cat "$MODEM_RUNDIR/${modem_config}_dir/generation" 2>/dev/null)" = "$QMODEM_GENERATION" ] || return\n'
        '        local end_up="$(awk \'{print int($1)}\' /proc/uptime 2>/dev/null || echo 0)"\n'
        '        if [ $((end_up - start_up)) -ge 600 ]; then\n'
        '            retry_wait=5\n'
        '        else\n'
        '            case "$retry_wait" in\n'
        '                5) retry_wait=15 ;;\n'
        '                15) retry_wait=30 ;;\n'
        '                *) retry_wait=60 ;;\n'
        '            esac\n'
        '        fi\n'
        '        m_debug "quectel-CM exited, retrying dial in ${retry_wait}s"\n'
        '        sleep "$retry_wait"\n'
        '    done'
    )
    assert old_block in txt, f"R2 qmi_dial loop not found in {f}"
    f.write_text(txt.replace(old_block, new_block, 1), encoding="utf-8")
    dial_hits += 1
    print(f"Patched R2 (QMI backoff + 256KiB dial_log cap) in {f}")
assert dial_hits > 0, "modem_dial.sh not found"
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
