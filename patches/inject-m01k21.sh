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
    # 5e. Guard lockcell_qualcomm boot hook persistence: only save hook if AT command returned OK without ERROR
    hook_old = '        qmodem_lockcell_boot_hook_sync "$config_section" "$en_boot_hook" "$lockcell_boot_cmd"'
    hook_new = (
        '        if echo "$res" | grep -q "OK" && ! echo "$res" | grep -qi "ERROR"; then\n'
        '            qmodem_lockcell_boot_hook_sync "$config_section" "$en_boot_hook" "$lockcell_boot_cmd"\n'
        '        fi'
    )
    assert hook_old in txt, f"lockcell_qualcomm boot hook line not found in {qsh}"
    txt = txt.replace(hook_old, hook_new, 1)
    qsh.write_text(txt, encoding="utf-8")
    print(f"Patched serving cell + 5G QSCAN + lock status + lockcell hook guard in {qsh}")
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
    # 6. Check actual AT result in setNeighborCell (unlock & apply) so ERROR does not show fake success
    txt, n8 = re.subn(
        r"if\s*\(result\)\s*\{\s*ui\.addNotification\(null,\s*E\('p',\s*_\('Cell unlocked successfully'\)\),\s*'success'\);",
        "var _uRaw = JSON.stringify(result || '');\n\t\t\t\t\tif (result && !/ERROR|Failed/i.test(_uRaw)) {\n\t\t\t\t\t\tui.addNotification(null, E('p', _('Cell unlocked successfully')), 'success');",
        txt, count=1
    )
    txt, n9 = re.subn(
        r"if\s*\(result\)\s*\{\s*ui\.addNotification\(null,\s*E\('p',\s*_\('Lock cell configuration applied successfully'\)\),\s*'success'\);",
        "var _lRaw = JSON.stringify(result || '');\n\t\t\t\t\tif (result && !/ERROR|Failed/i.test(_lRaw)) {\n\t\t\t\t\t\tui.addNotification(null, E('p', _('Lock cell configuration applied successfully')), 'success');",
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

# N2: quectel_QMI_WWAN qmi_wwan_q.c
qmi_hits = 0
for f in root.rglob("qmi_wwan_q.c"):
    if "quectel_QMI_WWAN" not in str(f):
        continue
    txt = f.read_text(encoding="utf-8", errors="ignore")
    new_txt, n = re.subn(
        r'if\s*\(skb_len\s*>\s*qmap_net->mtu\)\s*\{\s*'
        r'dev_info\(dev,\s*"drop skb_len=%x larger than mtu=%d\\n",\s*skb_len,\s*qmap_net->mtu\);\s*'
        r'goto error_pkt;\s*\}',
        lambda _m: (
            '{\n'
            '\t\t\tunsigned int rx_mtu_limit = qmap_net->mtu < 1500 ? 1500 : qmap_net->mtu;\n'
            '\t\t\tif (skb_len > rx_mtu_limit) {\n'
            '\t\t\t\tdev_info(dev, "drop skb_len=%u larger than rx_limit=%u (mtu=%d)\\n", skb_len, rx_mtu_limit, qmap_net->mtu);\n'
            '\t\t\t\tgoto skip_pkt;\n'
            '\t\t\t}\n'
            '\t\t}'
        ),
        txt
    )
    assert n >= 1, f"N2 qmap_net->mtu check not found in {f}"
    f.write_text(new_txt, encoding="utf-8")
    qmi_hits += 1
    print(f"Patched N2 (QMAP RX ceiling >= 1500 + skip_pkt, {n} site(s)) in {f}")
assert qmi_hits > 0, "quectel_QMI_WWAN/src/qmi_wwan_q.c not found"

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
