#!/bin/sh
# Scoped to one RM500Q USB enumeration. Never claim an already enabled setting.
m01_live_ready() {
    local dir=/var/run/qmodem
    [ "$at_port" = "$(uci -q get "qmodem.$config_section.at_port")" ] &&
    [ "$(cat "$dir/m01-$config_section.ok" 2>/dev/null)" = "$live_token" ] &&
    [ "$(jsonfilter -i "$dir/settings/$config_section.json" -e '@.state' 2>/dev/null)" = ready ] &&
    [ "$(m01_token "$config_section")" = "$live_token" ]
}

m01_meas_rows() {
    awk -F, '
    {gsub(/[ \t\r]/,"")}
    $1=="+QNWCFG:\"nr5g_meas_info\"" && $2=="1" && (NF==6 || NF==7) &&
    $3~/^[0-9]+$/ && $3+0>0 && $3+0<=3279165 &&
    $4~/^[0-9]+$/ && $4+0<=1007 &&
    $5~/^-[0-9]+$/ && $5+0>=-156 && $5+0<=-31 &&
    $6~/^-?[0-9]+$/ && $6+0>=-43 && $6+0<=20 &&
    !($5==-140 && $6==-40) && !seen[$3,$4]++ {print $3,$4,$5,$6}'
}

# Start before enabling. No inherited RPC pipes or operation lock while asleep.
m01_expire_live() {
    local saved until now reply tries=0
    while [ "$tries" -lt 5 ]; do
        read -r saved until < "$lease" || return
        [ "$saved" = "$live_token" ] || return
        now=$(m01_uptime)
        if [ "$now" -lt "$until" ]; then sleep $((until-now)); continue; fi
        exec 8>/var/lock/m01-cell.lock
        flock 8 || return
        read -r saved until < "$lease" || return
        [ "$saved" = "$live_token" ] || return
        if [ "$(m01_uptime)" -ge "$until" ]; then
            at_port=$(uci -q get "qmodem.$config_section.at_port")
            if m01_live_ready &&
               reply=$(m01_tx 'AT+QNWCFG="nr5g_meas_info",0') && m01_ok "$reply" &&
               reply=$(m01_tx 'AT+QNWCFG="nr5g_meas_info"') && m01_ok "$reply" &&
               printf '%s\n' "$reply" | tr -d '\r \t' | grep -qx '+QNWCFG:"nr5g_meas_info",0'; then
                rm -f "$lease"
                return
            fi
            tries=$((tries+1))
        fi
        exec 8>&-
        sleep 2
    done
    logger -t m01-cell 'NR measurement restore unconfirmed'
}

m01_live_nr() {
    local raw rows saved until lease="/var/run/qmodem/m01-$config_section.live" owned=0
    raw=$(m01_tx 'AT+QNWCFG="nr5g_meas_info"') && m01_ok "$raw" || return 1
    if [ -r "$lease" ] && read -r saved until < "$lease" && [ "$saved" = "$live_token" ]; then owned=1; fi
    if printf '%s\n' "$raw" | tr -d '\r \t' | grep -qx '+QNWCFG:"nr5g_meas_info",0'; then
        # A previous attempt may have lost the response. Let its worker finish.
        [ "$owned" = 0 ] && m01_live_ready || return 1
        printf '%s %s\n' "$live_token" "$(($(m01_uptime)+25))" > "$lease.tmp" && mv "$lease.tmp" "$lease" || return 1
        (exec 8>&- </dev/null >/dev/null 2>&1; trap '' HUP; m01_expire_live) &
        raw=$(m01_tx 'AT+QNWCFG="nr5g_meas_info",1') && m01_ok "$raw" || return 1
        json_add_string live_state warming
        return 0
    fi
    if [ "$owned" = 1 ]; then
        printf '%s %s\n' "$live_token" "$(($(m01_uptime)+25))" > "$lease.tmp" && mv "$lease.tmp" "$lease" || return 1
    fi
    rows=$(printf '%s\n' "$raw" | m01_meas_rows)
    if [ -z "$rows" ]; then json_add_string live_state empty; return 0; fi
    json_add_string live_state ready
    json_select NR
    local freq id power quality
    while read -r freq id power quality; do
        json_add_object ""
        json_add_string neighbourcell "NR5G 测量"
        json_add_string arfcn "$freq"
        json_add_string pci "$id"
        json_add_string rsrp "$power"
        json_add_string rsrq "$quality"
        json_close_object
    done <<EOF
$rows
EOF
    json_select ..
}
