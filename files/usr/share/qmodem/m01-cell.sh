#!/bin/sh
# RM500Q-GL, Qualcomm QNWLOCK. All transactions are serialized with reset/scan.
# Callers provide m01_tx (raw response, transport errors fail) and m01_renew.
m01_ok() {
    printf '%s\n' "$1" | awk '
    { sub(/\r$/, ""); sub(/^[ \t]+/, ""); sub(/[ \t]+$/, "") }
    !NF { next }
    toupper($0) ~ /(ERROR|NO CARRIER|TIMEOUT|TIMED OUT|BUSY|FAILED|POWERED DOWN)/ { bad=1 }
    $0=="OK" { ok++; next }
    ok && !/^\+(C5GREG|CEREG|CREG|CGREG|CGEV|QIND|QNETDEVSTATUS|QCSQ|CSQ|QNWINFO):/ { bad=1 }
    END { exit (bad || ok!=1) }'
}
m01_response_status() { if m01_ok "$1"; then echo ok; else echo unknown; fi; }

# One canonical target or "free". No substring matches and no implicit PCI zero.
m01_parse() {
    m01_ok "$1" || return 1
    printf '%s\n' "$1" | awk -v d="$2" '
    { gsub(/[\r \t]/,"") }
    !NF || $0=="OK" || /^\+(C5GREG|CEREG|CREG|CGREG|CGEV|QIND|QNETDEVSTATUS|QCSQ|CSQ|QNWINFO):/ { next }
    $0=="AT+QNWLOCK=\"" d "\"" { next }
    {
        prefix="+QNWLOCK:\"" d "\","
        if (index($0,prefix)!=1 || ++n>1) { bad=1; next }
        v=substr($0,length(prefix)+1)
        if (v=="0") { out="free"; next }
        k=split(v,x,",")
        for(i=1;i<=k;i++) if(x[i]!~/^(0|[1-9][0-9]*)$/) bad=1
        if(d=="common/5g" && k==4 && x[1]+0<=1007 && x[2]+0>0 && x[2]+0<=3279165 &&
           x[3]~/^(15|30|60|120|240)$/ && x[4]+0>=1 && x[4]+0<=1024) out=v
        else if(d=="common/4g" && k==3 && x[1]=="1" && x[2]+0>0 && x[2]+0<=262143 && x[3]+0<=503) out=v
        else bad=1
    }
    END {
        if (!n && d=="common/5g") out="free"
        if (bad || out=="") exit 1
        print out
    }'
}
m01_query() {
    local raw
    raw=$(m01_tx "AT+QNWLOCK=\"$1\"") && m01_parse "$raw" "$1"
}
m01_parse_serving() {
    m01_ok "$1" || return 1
    printf '%s\n' "$1" | awk '
    function scs_khz(v) {
        if (v=="0" || v=="15") return "15"
        if (v=="1" || v=="30") return "30"
        if (v=="2" || v=="60") return "60"
        if (v=="3" || v=="120") return "120"
        if (v=="4" || v=="240") return "240"
        return v
    }
    {
        sub(/\r$/, "")
        if (index($0, "+QENG:") == 0) next
        sub(/^.*\+QENG:[ \t]*/, "")
        gsub(/[" \t]/, "")
        n = split($0, f, ",")
        if (f[1] == "servingcell") {
            if (f[2] != "NOCONN" && f[2] != "CONNECT") { rat="SEARCH"; mode=f[2]; searching=1; next }
            if (f[3] == "NR5G-SA") {
                rat="NR"; mode="NR5G-SA"; plmn=f[5] "-" f[6]
                pci=f[8]; arfcn=f[10]; band=f[11]
                rsrp=f[13]; rsrq=f[14]; sinr=f[15]; scs=scs_khz(f[16])
            } else if (f[3] == "LTE") {
                rat="LTE"; mode="LTE"; plmn=f[5] "-" f[6]
                pci=f[8]; arfcn=f[9]; band=f[10]
                rsrp=f[14]; rsrq=f[15]; sinr=f[17]; scs=""
            } else if (rat == "") {
                rat="SEARCH"; mode=(f[2] != "" ? f[2] : "SEARCH")
            }
        } else if (searching) next
        else if (f[1] == "LTE" && rat != "ENDC") {
            rat="LTE"; mode="LTE"; plmn=f[3] "-" f[4]
            pci=f[6]; arfcn=f[7]; band=f[8]
            rsrp=f[12]; rsrq=f[13]; sinr=f[15]; scs=""
        } else if (f[1] == "NR5G-NSA") {
            rat="ENDC"; mode="NR5G-NSA"; plmn=f[2] "-" f[3]
            pci=f[4]; rsrp=f[5]; sinr=f[6]; rsrq=f[7]
            arfcn=f[8]; band=f[9]; scs=scs_khz(f[11])
        }
    }
    END {
        if (rat == "") exit 1
        if (rat != "SEARCH" && (pci !~ /^[0-9]+$/ || pci+0 > (rat=="LTE" ? 503 : 1007) ||
            arfcn !~ /^[0-9]+$/ || arfcn+0 < 1 || band !~ /^[0-9]+$/ || band+0 < 1 ||
            plmn !~ /^[0-9][0-9][0-9]-[0-9][0-9][0-9]?$/)) exit 1
        for (k in f) delete f[k]
        if (rsrp == "-") rsrp=""
        if (rsrq == "-") rsrq=""
        if (sinr == "-") sinr=""
        if (scs == "-") scs=""
        printf "%s|%s|%s|%s|%s|%s|%s|%s|%s|%s\n", rat, mode, band, arfcn, pci, scs, rsrp, rsrq, sinr, plmn
    }'
}
m01_reset_serving() {
    srv_rat="" srv_mode="" srv_band="" srv_arfcn="" srv_pci=""
    srv_scs="" srv_rsrp="" srv_rsrq="" srv_sinr="" srv_plmn=""
}
m01_read_serving() {
    local raw parsed IFS
    m01_reset_serving
    raw=$(m01_tx 'AT+QENG="servingcell"') && parsed=$(m01_parse_serving "$raw") || return 1
    IFS='|' read -r srv_rat srv_mode srv_band srv_arfcn srv_pci srv_scs srv_rsrp srv_rsrq srv_sinr srv_plmn <<EOF
$parsed
EOF
    [ -n "$srv_rat" ]
}
m01_target_matched() {
    if [ "$1" = 1 ]; then
        case "$srv_rat" in NR|ENDC) ;; *) return 1;; esac
        [ -z "$srv_band" ] || [ "$srv_band" = "$band" ] || return 1
        [ -z "$srv_scs" ] || [ "$srv_scs" = "$((15 << scs))" ] || return 1
    else
        [ "$srv_rat" = LTE ] || return 1
    fi
    [ "$srv_pci" = "$2" ] && [ "$srv_arfcn" = "$3" ]
}
m01_rf_current() {
    local main
    m01_current || return 1
    main=$(uci -q get "qmodem.$section.override_at_port") || main=""
    [ -n "$main" ] || main=$(uci -q get "qmodem.$section.at_port") || return 1
    [ "$main" = "$at_port" ]
}
m01_cfun() {
    local raw
    raw=$(m01_tx 'AT+CFUN?') && m01_ok "$raw" || return 1
    printf '%s\n' "$raw" | awk '/^\+CFUN:/ {gsub(/[ \t\r]/,""); v=substr($0,7); n++}
        END { if (n!=1 || v!~/^[0-9]+$/) exit 1; print v }'
}
m01_uptime() { cut -d. -f1 /proc/uptime; }

# This child inherits the operation lock. Losing the web caller must not
# interrupt recovery. Never repeat CFUN=4, even on a transport error.
m01_rf_worker() {
    trap '' HUP INT TERM
    local state try observed=0 reply=""
    m01_rf_current || return 2
    reply=$(m01_tx 'AT+CFUN=4') && m01_ok "$reply" && observed=1 || :
    for try in 1 2 3 4; do
        sleep 1
        m01_rf_current || return 2
        state=$(m01_cfun) || state=unknown
        case "$state" in
            1)
                # A delayed transition may follow a lost close reply.
                if [ "$try" != 1 ]; then
                    [ "$observed" = 1 ] || return 3
                    return 0
                fi
                continue;;
            4) observed=1;;
            unknown) ;;
            *) return 2;;
        esac
        [ "$try" -lt 4 ] && [ "$(m01_uptime)" -lt "$deadline" ] || return 1
        m01_rf_current || return 2
        m01_tx 'AT+CFUN=1' >/dev/null || :
    done
    return 1
}
m01_rf_cycle() {
    local raw now last old deadline pid rc=0
    rf_status=skipped
    m01_rf_current && [ "$(m01_cfun)" = 1 ] || return 1
    raw=$(m01_tx 'AT+CPIN?') && m01_ok "$raw" &&
        printf '%s\n' "$raw" | tr -d '\r' | grep -qE '^\+CPIN: *READY *$' || return 1
    now=$(m01_uptime) || return 1
    if [ "$action" != reselect ] && [ -s "$stamp.rf" ] &&
       read -r last old < "$stamp.rf" && [ "$old" = "$token" ] && [ "$((now-last))" -lt 15 ]; then
        rf_status=cooldown
        return 1
    fi
    deadline=$((now+45))
    printf '%s %s\n' "$now" "$token" > "$stamp.rf.tmp" && mv "$stamp.rf.tmp" "$stamp.rf" || return 1
    m01_reset_serving
    rf_status=rf_unverified
    m01_rf_worker </dev/null >/dev/null 2>&1 &
    pid=$!
    wait "$pid" || rc=$?
    case "$rc" in
        0) rf_status=restored; return 0;;
        2) rf_status=identity_changed;;
        3) rf_status=cycle_unconfirmed; return 1;;
    esac
    logger -t m01-cell "RF recovery unconfirmed section=$section status=$rf_status"
    return 1
}
m01_mismatch() {
    case "$srv_rat" in
        LTE) [ -n "$srv_arfcn" ] && [ -n "$srv_pci" ];;
        NR) [ "$action" = lock ] && [ -n "$srv_band" ] && [ -n "$srv_scs" ] &&
            [ -n "$srv_pci" ] && [ -n "$srv_arfcn" ] &&
            { [ "$srv_pci" != "$pci" ] || [ "$srv_arfcn" != "$arfcn" ]; };;

        *) return 1;;
    esac
}
m01_observe() {
    local pref first
    m01_current && m01_read_serving || return 0
    [ "$auto_reselect" = 1 ] && [ "$saved" = 1 ] || return 0
    if [ "$action" = unlock ]; then
        [ "$had_nr" = 1 ] || return 0
    else
        [ "$rat" = 1 ] || return 0
    fi
    m01_mismatch || return 0
    first="$srv_rat:$srv_arfcn:$srv_pci"
    sleep 1
    m01_current || { m01_reset_serving; return 1; }
    m01_read_serving && m01_mismatch || return 0
    [ "$first" = "$srv_rat:$srv_arfcn:$srv_pci" ] || return 0
    rf_status=skipped
    pref=$(m01_tx 'AT+QNWPREFCFG="mode_pref"') && m01_ok "$pref" &&
        printf '%s\n' "$pref" | tr -d '\r "' | grep -qiE '^\+QNWPREFCFG:mode_pref,(AUTO|([A-Z0-9]+:)*NR5G(:[A-Z0-9]+)*)$' || return 0
    pref=$(m01_tx 'AT+QNWPREFCFG="nr5g_disable_mode"') && m01_ok "$pref" &&
        printf '%s\n' "$pref" | tr -d '\r "' | grep -qiE '^\+QNWPREFCFG:nr5g_disable_mode,(0|2)$' || return 0
    if m01_rf_cycle; then
        reselected=1
        if [ "$action" = unlock ]; then
            m01_wait_target any_nr "" "" 6 || :
        else
            m01_wait_target "$rat" "$pci" "$arfcn" 6 || :
        fi
    fi
}
m01_wait_target() {
    local t_rat="$1" t_pci="$2" t_arfcn="$3" max="${4:-6}" i=0
    while [ "$i" -lt "$max" ]; do
        sleep 1
        i=$((i + 1))
        m01_current || { m01_reset_serving; return 1; }
        m01_read_serving || continue
        if [ "$t_rat" = any_nr ]; then
            case "$srv_rat" in NR|ENDC) return 0;; esac
        elif m01_target_matched "$t_rat" "$t_pci" "$t_arfcn"; then
            return 0
        fi
    done
    return 1
}
m01_post_scan_recover() {
    local section="$1" pre_nr="$2" token stamp action=scan_recover rf_status=not_requested pref sim
    [ "$pre_nr" = 1 ] || return 0
    token=$(m01_token "$section") || return 0
    stamp="/var/run/qmodem/m01-$section"
    m01_current && m01_read_serving || return 0
    [ "$srv_rat" = LTE ] || return 0
    sleep 1
    m01_current && m01_read_serving || return 0
    [ "$srv_rat" = LTE ] || return 0
    [ "$(m01_query common/4g 2>/dev/null)" = free ] || return 0
    pref=$(m01_tx 'AT+QNWPREFCFG="mode_pref"') && m01_ok "$pref" &&
        printf '%s\n' "$pref" | tr -d '\r "' | grep -qiE '^\+QNWPREFCFG:mode_pref,(AUTO|([A-Z0-9]+:)*NR5G(:[A-Z0-9]+)*)$' || return 0
    pref=$(m01_tx 'AT+QNWPREFCFG="nr5g_disable_mode"') && m01_ok "$pref" &&
        printf '%s\n' "$pref" | tr -d '\r "' | grep -qiE '^\+QNWPREFCFG:nr5g_disable_mode,(0|2)$' || return 0
    if m01_rf_cycle; then
        m01_wait_target any_nr "" "" 6 || :
        if [ "$srv_rat" = NR ]; then
            sim=$(m01_sim_fast "$section" "$srv_plmn" 2>/dev/null) || sim=""
            [ -z "$sim" ] || m01_record_sa_vars "$section" "$sim" || :
        fi
    fi
}
m01_norm_iccid() {
    local v
    v=$(printf '%s' "$1" | tr -d '\r \t"' | tr 'a-f' 'A-F')
    case "$v" in ''|*[!0-9A-F]*) return 1;; esac
    [ "${#v}" -ge 18 ] && [ "${#v}" -le 22 ] || return 1
    if [ "${#v}" = 20 ] || [ "${#v}" = 22 ]; then
        v=${v%F}
    fi
    printf '%s\n' "$v"
}
m01_sim() {
    local raw id
    raw=$(m01_tx AT+QCCID) && m01_ok "$raw" || return 1
    id=$(printf '%s\n' "$raw" | tr -d '\r' | tr 'a-f' 'A-F' | sed -nE 's/^[[:space:]]*\+QCCID:[[:space:]]*"?([0-9A-F]{18,22})"?[[:space:]]*$/\1/p')
    id=$(m01_norm_iccid "$id") || return 1
    id=$(printf '%s' "$id" | sha256sum | awk '{print $1}')
    [ "${#id}" = 64 ] && printf '%s\n' "$id"
}
m01_sim_invalidate() {
    case "$1" in ''|*[!a-zA-Z0-9_]*) return 0;; esac
    rm -f "/var/run/qmodem/m01-$1.sim" 2>/dev/null || :
}
m01_sim_save() {
    local sec="$1" sim="$2" plmn="$3" tok
    case "$sec" in ''|*[!a-zA-Z0-9_]*) return 0;; esac
    case "$sim" in ''|*[!0-9a-f]*) return 0;; esac
    [ "${#sim}" = 64 ] || return 0
    tok=$(m01_token "$sec" 2>/dev/null) || return 0
    mkdir -p /var/run/qmodem 2>/dev/null || return 0
    printf '%s %s %s\n' "$tok" "$sim" "$plmn" > "/var/run/qmodem/m01-$sec.sim.tmp" 2>/dev/null &&
        mv -f "/var/run/qmodem/m01-$sec.sim.tmp" "/var/run/qmodem/m01-$sec.sim" 2>/dev/null || :
}
m01_sim_refresh() {
    local sec="$1" plmn="$2" sim
    sim=$(m01_sim) || return 1
    m01_sim_save "$sec" "$sim" "$plmn"
    printf '%s\n' "$sim"
}
m01_sim_fast() {
    local sec="$1" plmn="$2" tok saved_tok saved_sim saved_plmn
    case "$sec" in ''|*[!a-zA-Z0-9_]*) return 1;; esac
    tok=$(m01_token "$sec" 2>/dev/null) || return 1
    if [ -r "/var/run/qmodem/m01-$sec.sim" ] &&
       read -r saved_tok saved_sim saved_plmn < "/var/run/qmodem/m01-$sec.sim" &&
       [ "$saved_tok" = "$tok" ] && [ "${#saved_sim}" = 64 ]; then
        if [ -z "$plmn" ] || [ -z "$saved_plmn" ] || [ "$plmn" = "$saved_plmn" ]; then
            if [ -n "$plmn" ] && [ -z "$saved_plmn" ]; then
                m01_sim_save "$sec" "$saved_sim" "$plmn"
            fi
            printf '%s\n' "$saved_sim"
            return 0
        fi
    fi
    m01_sim_refresh "$sec" "$plmn"
}
m01_sim_plmn() {
    local sec="$1" tok saved_tok saved_sim saved_plmn
    case "$sec" in ''|*[!a-zA-Z0-9_]*) return 1;; esac
    tok=$(m01_token "$sec" 2>/dev/null) || return 1
    if [ -r "/var/run/qmodem/m01-$sec.sim" ] &&
       read -r saved_tok saved_sim saved_plmn < "/var/run/qmodem/m01-$sec.sim" &&
       [ "$saved_tok" = "$tok" ] && [ -n "$saved_plmn" ]; then
        printf '%s\n' "$saved_plmn"
        return 0
    fi
    return 1
}
m01_ledger_file() {
    local sec="$1" sim="$2" tag
    case "$sec" in ''|*[!a-zA-Z0-9_]*) return 1;; esac
    case "$sim" in ''|*[!0-9a-f]*) return 1;; esac
    [ "${#sim}" = 64 ] || return 1
    tag=$(printf '%.16s' "$sim")
    [ "${#tag}" = 16 ] || return 1
    printf '/var/run/qmodem/m01-ledger-%s-%s.tsv\n' "$sec" "$tag"
}
m01_ledger_upsert() (
    local sec="$1" sim="$2" file now existing oldest count rc=0
    file=$(m01_ledger_file "$sec" "$sim") || exit 1
    now=$(m01_uptime 2>/dev/null)
    case "$now" in ''|*[!0-9]*) now=0;; esac
    umask 077
    mkdir -p /var/lock /var/run/qmodem 2>/dev/null || exit 1
    exec 7>/var/lock/m01-ledger.lock
    flock -n 7 || exit 0
    if [ ! -f "$file" ]; then
        existing=$(ls -1tr /var/run/qmodem/m01-ledger-"$sec"-*.tsv 2>/dev/null || :)
        count=$(printf '%s\n' "$existing" | sed '/^$/d' | wc -l)
        if [ "${count:-0}" -ge 4 ]; then
            oldest=$(printf '%s\n' "$existing" | sed -n '1p')
            [ -z "$oldest" ] || rm -f "$oldest" 2>/dev/null || :
        fi
    fi
    awk -v file="$file" -v now="$now" '
    function scs_code(v) {
        if (v=="0" || v=="15") return "0"
        if (v=="1" || v=="30") return "1"
        if (v=="2" || v=="60") return "2"
        if (v=="3" || v=="120") return "3"
        if (v=="4" || v=="240") return "4"
        return ""
    }
    function merge_plmn(a, b,    na, nb, i, j, pa, pb, out, seen_p) {
        out = ""
        na = split(a, pa, "/")
        for (i = 1; i <= na; i++) {
            if (pa[i] ~ /^[0-9][0-9][0-9]-[0-9][0-9][0-9]?$/ && !seen_p[pa[i]]++)
                out = (out == "" ? pa[i] : out "/" pa[i])
        }
        nb = split(b, pb, "/")
        for (j = 1; j <= nb; j++) {
            if (pb[j] ~ /^[0-9][0-9][0-9]-[0-9][0-9][0-9]?$/ && !seen_p[pb[j]]++)
                out = (out == "" ? pb[j] : out "/" pb[j])
        }
        return out
    }
    function valid_rsrp(v) { return (v ~ /^-[0-9]+$/ && v+0 >= -156 && v+0 <= -31) ? v : "" }
    function valid_rsrq(v) { return (v ~ /^-?[0-9]+$/ && v+0 >= -43 && v+0 <= 20) ? v : "" }
    BEGIN {
        dirty = 0; n_keys = 0
        while ((getline line < file) > 0) {
            sub(/\r$/, "", line)
            nc = split(line, f, "\t")
            if (nc < 8) continue
            k = f[1] ":" f[2]
            if (!(k in idx)) { keys[++n_keys] = k; idx[k] = n_keys }
            arfcn[k]=f[1]; pci[k]=f[2]; band[k]=f[3]; scs[k]=f[4]
            plmn[k]=f[5]; src[k]=f[6]; upd[k]=f[7]+0; conf[k]=f[8]+0
            rsrp[k]=(nc >= 9 ? valid_rsrp(f[9]) : "")
            rsrq[k]=(nc >= 10 ? valid_rsrq(f[10]) : "")
        }
        close(file)
    }
    {
        sub(/\r$/, "")
        nc_in = split($0, x, "|")
        if (nc_in < 5) next
        isrc = x[1]; ia = x[2]; ip = x[3]; ib = x[4]; is = scs_code(x[5]); ipl = x[6]
        ir = (nc_in >= 7 ? valid_rsrp(x[7]) : "")
        iq = (nc_in >= 8 ? valid_rsrq(x[8]) : "")
        if (ir == "-140" && iq == "-40") { ir = ""; iq = "" }
        if (isrc != "serving" && isrc != "qscan") next
        if (ia !~ /^[0-9]+$/ || ia+0 < 1 || ia+0 > 3279165) next
        if (ip !~ /^[0-9]+$/ || ip+0 > 1007) next
        if (ib !~ /^[0-9]+$/ || ib+0 < 1 || ib+0 > 1024) next
        if (is == "") next
        k = ia ":" ip
        if (!(k in b_seen)) {
            b_seen[k] = 1; b_order[++n_batch] = k
            b_src[k] = isrc; b_a[k] = ia; b_p[k] = ip; b_b[k] = ib; b_s[k] = is
            b_pl[k] = merge_plmn("", ipl); b_conf[k] = 0
            b_r[k] = ir; b_q[k] = iq
        } else {
            b_pl[k] = merge_plmn(b_pl[k], ipl)
            if (isrc == "serving") {
                b_src[k] = "serving"; b_b[k] = ib; b_s[k] = is; b_conf[k] = 0
                if (ir != "") { b_r[k] = ir; b_q[k] = iq }
            } else {
                if (b_src[k] != "serving" && (b_b[k] != ib || b_s[k] != is)) b_conf[k] = 1
                if (ir != "" && (b_r[k] == "" || ir+0 > b_r[k]+0)) { b_r[k] = ir; b_q[k] = iq }
            }
        }
    }
    END {
        for (bi = 1; bi <= n_batch; bi++) {
            k = b_order[bi]
            if (!(k in idx)) {
                keys[++n_keys] = k; idx[k] = n_keys
                arfcn[k] = b_a[k]; pci[k] = b_p[k]; band[k] = b_b[k]; scs[k] = b_s[k]
                plmn[k] = b_pl[k]; src[k] = b_src[k]; upd[k] = now; conf[k] = b_conf[k]
                rsrp[k] = b_r[k]; rsrq[k] = b_q[k]
                dirty = 1
                continue
            }
            merged_p = merge_plmn(plmn[k], b_pl[k])
            next_r = (b_r[k] != "" ? b_r[k] : rsrp[k])
            next_q = (b_r[k] != "" ? b_q[k] : (b_q[k] != "" ? b_q[k] : rsrq[k]))
            if (b_src[k] == "serving" && !b_conf[k]) {
                if (band[k] != b_b[k] || scs[k] != b_s[k] || plmn[k] != merged_p ||
                    src[k] != "serving" || conf[k] != 0 || rsrp[k] == "" && next_r != "" ||
                    (now - upd[k]) >= 60) {
                    band[k] = b_b[k]; scs[k] = b_s[k]; plmn[k] = merged_p
                    src[k] = "serving"; conf[k] = 0; upd[k] = now
                    rsrp[k] = next_r; rsrq[k] = next_q; dirty = 1
                }
            } else {
                new_conf = b_conf[k]
                if (!new_conf && src[k] == "serving" && (band[k] != b_b[k] || scs[k] != b_s[k]))
                    new_conf = 1
                new_src = (src[k] == "serving" ? "serving" : "qscan")
                new_b = (new_conf && src[k] == "serving") ? band[k] : b_b[k]
                new_s = (new_conf && src[k] == "serving") ? scs[k] : b_s[k]
                if (band[k] != new_b || scs[k] != new_s || plmn[k] != merged_p ||
                    src[k] != new_src || conf[k] != new_conf || rsrp[k] != next_r ||
                    upd[k] != now) {
                    band[k] = new_b; scs[k] = new_s; plmn[k] = merged_p
                    src[k] = new_src; conf[k] = new_conf; upd[k] = now
                    rsrp[k] = next_r; rsrq[k] = next_q; dirty = 1
                }
            }
        }
        if (!dirty) exit 0
        while (n_keys > 64) {
            min_i = 1
            for (i = 2; i <= n_keys; i++) {
                k1 = keys[i]; km = keys[min_i]
                p1 = (src[k1] == "serving" ? 1 : 0); pm = (src[km] == "serving" ? 1 : 0)
                if (p1 < pm || (p1 == pm && upd[k1] < upd[km])) min_i = i
            }
            drop_k = keys[min_i]
            delete idx[drop_k]
            for (i = min_i; i < n_keys; i++) keys[i] = keys[i + 1]
            n_keys--
        }
        tmp = file ".tmp"
        for (i = 1; i <= n_keys; i++) {
            k = keys[i]
            printf "%s\t%s\t%s\t%s\t%s\t%s\t%d\t%d\t%s\t%s\n", arfcn[k], pci[k], band[k], scs[k], plmn[k], src[k], upd[k], conf[k], rsrp[k], rsrq[k] > tmp
        }
        close(tmp)
        exit 9
    }' || rc=$?
    if [ "$rc" = 9 ] && [ -f "$file.tmp" ]; then
        mv -f "$file.tmp" "$file" 2>/dev/null || rm -f "$file.tmp" 2>/dev/null || :
    fi
    exit 0
)
m01_record_sa_vars() {
    local sec="$1" sim="$2"
    [ "$srv_rat" = NR ] || return 0
    [ "$srv_rsrp" = -140 ] && [ "$srv_rsrq" = -40 ] && return 0
    [ -n "$srv_arfcn" ] && [ -n "$srv_pci" ] && [ -n "$srv_band" ] && [ -n "$srv_scs" ] || return 0
    printf 'serving|%s|%s|%s|%s|%s|%s|%s\n' "$srv_arfcn" "$srv_pci" "$srv_band" "$srv_scs" "$srv_plmn" "$srv_rsrp" "$srv_rsrq" |
        m01_ledger_upsert "$sec" "$sim"
}
m01_tap_serving() (
    local sec="$1" raw="$2" parsed IFS srv_rat srv_mode srv_band srv_arfcn srv_pci srv_scs srv_rsrp srv_rsrq srv_sinr srv_plmn sim
    parsed=$(m01_parse_serving "$raw") || exit 0
    IFS='|' read -r srv_rat srv_mode srv_band srv_arfcn srv_pci srv_scs srv_rsrp srv_rsrq srv_sinr srv_plmn <<EOF
$parsed
EOF
    if [ "$srv_rat" = SEARCH ]; then
        m01_sim_invalidate "$sec"
        exit 0
    fi
    [ "$srv_rat" = NR ] || exit 0
    [ "$srv_rsrp" = -140 ] && [ "$srv_rsrq" = -40 ] && exit 0
    sim=$(m01_sim_fast "$sec" "$srv_plmn") || exit 0
    m01_record_sa_vars "$sec" "$sim"
)
m01_record_qscan_file() {
    local sec="$1" sim="$2" nr_file="$3"
    [ -s "$nr_file" ] || return 0
    awk -F, '
    /^\+QSCAN: *"NR5G"/ {
        gsub(/[\r \t"]/, "")
        sub(/^\+QSCAN:/, "")
        if (NF >= 13) printf "qscan|%s|%s|%s|%s|%s-%s|%s|%s\n", $4, $5, $13, $9, $2, $3, $6, $7
    }' "$nr_file" | m01_ledger_upsert "$sec" "$sim"
}
m01_token() {
    local path real bus dev port
    [ "$(uci -q get "qmodem.$1.name" | tr A-Z a-z)" = rm500q-gl ] || return 1
    path=$(uci -q get "qmodem.$1.path") || return 1
    real=$(readlink -f "$path") || return 1
    case "$real" in /sys/devices/*) ;; *) return 1;; esac
    port=$(readlink -f "/sys/class/tty/${at_port##*/}/device") || return 1
    case "$port" in "$real"/*) ;; *) return 1;; esac
    bus=$(cat "$real/busnum") && dev=$(cat "$real/devnum") || return 1
    case "$bus:$dev" in :*|*:|*[!0-9:]*) return 1;; esac
    printf '%s:%s:%s\n' "$real" "$bus" "$dev"
}
m01_current() { [ "$(m01_token "$section")" = "$token" ] && m01_renew; }
m01_set_verify() {
    local domain="$1" value="$2" raw expected="$2" rb
    [ "$value" != 0 ] || expected=free
    m01_current || return 1
    raw=$(m01_tx "AT+QNWLOCK=\"$domain\",$value") && m01_ok "$raw" || return 1
    sleep "${3:-1}"
    m01_current && rb=$(m01_query "$domain") && [ "$rb" = "$expected" ]
}

# A new enumeration gets one decision, even after settings reload or SMS updates.
m01_policy() {
    local section="$1" enabled
    enabled=$(uci -q get "qmodem.$section.lockcell_boot_hook_enabled")
    case "$enabled" in
        1|on|yes|true|enabled) echo replay;;
        ''|0|off|no|false|disabled)
            [ "$(uci -q get qmodem.main.m01k21_auto_clear_5g_lock || echo 1)" = 1 ] || return 1
            echo check;;
        *) return 1;;
    esac
}
m01_custom() {
    { uci -q get "qmodem.$1.post_init_at_cmds"; uci -q get "qmodem.$1.pre_dial_at_cmds"; } | grep -qi QNWLOCK
}
m01_boot_locked() {
    local section="$1" token stamp policy cmd domain value bound sim delay current
    # 75 is reserved for preconditions, before any decision or AT write.
    token=$(m01_token "$section") || return 75
    [ -z "$first_token" ] || [ "$first_token" = "$token" ] || return 1
    first_token="$token"
    flock -n 5 || return 75
    [ "$(m01_token "$section")" = "$token" ] || return 1
    stamp="/var/run/qmodem/m01-$section"
    if [ "$(cat "$stamp.attempt" 2>/dev/null)" = "$token" ]; then
        [ "$(cat "$stamp.ok" 2>/dev/null)" = "$token" ]
        return $?
    fi
    policy=$(m01_policy "$section") || policy=skip
    if m01_custom "$section" || [ "$policy" = skip ]; then
        printf '%s\n' "$token" > "$stamp.ok" && printf '%s\n' "$token" > "$stamp.attempt"
        return $?
    fi
    printf '%s\n' "$token" > "$stamp.attempt" || return 1
    if [ "$policy" = replay ]; then
        cmd=$(uci -q get "qmodem.$section.lockcell_boot_hook_at_cmds") || return 1
        bound=$(uci -q get "qmodem.$section.lockcell_boot_hook_sim_id") || return 1
        case "$cmd" in
            'AT+QNWLOCK="common/5g",'*) domain=common/5g;;
            'AT+QNWLOCK="common/4g",'*) domain=common/4g;;
            *) return 1;;
        esac
        value=${cmd#*,}
        case "$value" in ''|0|*[!0-9,]*) return 1;; esac
        [ "$(m01_parse "$(printf '+QNWLOCK: "%s",%s\nOK' "$domain" "$value")" "$domain")" = "$value" ] || return 1
        delay=$(uci -q get "qmodem.$section.lockcell_boot_hook_delay")
        case "$delay" in ''|*[!0-9]*|????*) delay=15;; esac
        [ "$delay" -le 60 ] || delay=60
        sleep "$delay"
        m01_current || return 1
        sim=$(m01_sim) || { sleep 2; m01_current && sim=$(m01_sim) || return 1; }
        [ "$sim" = "$bound" ] && [ "$(m01_policy "$section")" = replay ] &&
          [ "$(uci -q get "qmodem.$section.lockcell_boot_hook_at_cmds")" = "$cmd" ] &&
          [ "$(uci -q get "qmodem.$section.lockcell_boot_hook_sim_id")" = "$sim" ] || return 1
        m01_custom "$section" && return 1
        current=$(m01_query "$domain") || return 1
        [ "$current" = "$value" ] || m01_set_verify "$domain" "$value" || return 1
    else
        m01_current || return 1
        current=$(m01_query common/5g) || { sleep 3; m01_current && current=$(m01_query common/5g) || return 1; }
        if [ "$current" != free ]; then
            [ "$(m01_policy "$section")" = check ] || return 1
            m01_custom "$section" && return 1
            logger -t m01-cell "boot section=$section residual NR lock detected" || :
            m01_set_verify common/5g 0 3 || return 1
            logger -t m01-cell "boot section=$section NR unlock verified" || :
        fi
    fi
    printf '%s\n' "$token" > "$stamp.ok"
}
m01_boot() {
    local first_token="" wait rc have_lease=1
    mkdir -p /var/lock /var/run/qmodem || return 1
    for wait in 0 2 5; do
        if [ "$wait" != 0 ]; then
            if [ -n "$2" ]; then
                if "$2" "$wait"; then
                    have_lease=1
                else
                    have_lease=0
                    [ -z "$first_token" ] || [ "$(m01_token "$1" 2>/dev/null)" = "$first_token" ] || break
                    continue
                fi
            else
                sleep "$wait"
            fi
        fi
        m01_boot_locked "$1" 5>/var/lock/m01-cell.lock && return 0
        rc=$?
        [ "$rc" = 75 ] || break
    done
    logger -t m01-cell "Boot policy not verified for $1; check SIM, port and readback"
    [ "$have_lease" = 1 ] || return 75
    return 1
}

m01_cell_config() (
    local section="$1" cmd="$2" sim="$3" key tmp bound dirty=0
    [ -n "$section" ] || exit 1
    umask 077
    exec 8>/var/lock/qmodem-config.lock
    flock -n 8 || exit 1
    local pending
    pending=$(uci -q changes qmodem) || exit 1
    [ -z "$pending" ] || exit 1
    tmp=$(mktemp -d /tmp/m01-cell.XXXXXX) || exit 1
    trap 'rm -f "$tmp/qmodem"; rmdir "$tmp" 2>/dev/null || :' EXIT
    cell_uci(){ uci -q -t "$tmp" "$@"; }
    [ "$(cell_uci get "qmodem.$section")" = modem-device ] || exit 1
    if [ "$4" = cancel ]; then
        bound=$(cell_uci get "qmodem.$section.lockcell_boot_hook_sim_id")
        # Never cancel a different card's saved policy.
        [ -z "$bound" ] || [ "$sim" = "$bound" ] || exit 3
    fi
    for key in enabled delay at_cmds sim_id; do
        key="qmodem.$section.lockcell_boot_hook_$key"
        if cell_uci get "$key" >/dev/null; then
            cell_uci delete "$key" || exit 1
            dirty=1
        fi
    done
    if [ -n "$cmd" ]; then
        [ -n "$sim" ] || exit 1
        cell_uci set "qmodem.$section.lockcell_boot_hook_sim_id=$sim" &&
        cell_uci set "qmodem.$section.lockcell_boot_hook_delay=15" &&
        cell_uci add_list "qmodem.$section.lockcell_boot_hook_at_cmds=$cmd" &&
        cell_uci set "qmodem.$section.lockcell_boot_hook_enabled=1" || exit 1
    fi
    [ "$dirty" = 1 ] || [ -n "$cmd" ] || exit 0
    cell_uci commit qmodem || exit 1
    if [ -n "$cmd" ]; then
        [ "$(uci -q get "qmodem.$section.lockcell_boot_hook_enabled")" = 1 ] &&
        [ "$(uci -q get "qmodem.$section.lockcell_boot_hook_at_cmds")" = "$cmd" ] &&
        [ "$(uci -q get "qmodem.$section.lockcell_boot_hook_sim_id")" = "$sim" ] || exit 1
    else
        for key in enabled delay at_cmds sim_id; do
            if uci -q get "qmodem.$section.lockcell_boot_hook_$key" >/dev/null; then exit 1; fi
        done
    fi
    exit 0
)

# request action and fields are decoded by set_neighborcell. Guard FD 5 is shared
# with startup so an outstanding boot action cannot supersede a manual operation.
m01_manual() {
    local section="$config_section" domain value cmd="" sim="" token stamp rc=0 had_nr=0 before=""
    ok4=0 ok5=0 reselected=0 camp_status="" rf_status=not_requested
    m01_reset_serving
    lock_status=busy
    flock -n 5 || return 1
    lock_status=identity_unknown
    token=$(m01_token "$section") || return 1
    stamp="/var/run/qmodem/m01-$section"
    if [ "$action" = reselect ]; then
        lock_status=reselect_failed
        m01_rf_cycle || return 1
        reselected=1
        verified=1
        saved=1
        m01_wait_target any_nr "" "" 6 || :
        if [ "$srv_rat" = NR ]; then
            sim=$(m01_sim_fast "$section" "$srv_plmn" 2>/dev/null) || sim=""
            [ -z "$sim" ] || m01_record_sa_vars "$section" "$sim" || :
        fi
        case "$srv_rat" in
            NR|ENDC) camp_status=nr_camped;;
            LTE) camp_status=fallback_lte;;
            SEARCH) camp_status=searching;;
            *) camp_status=unknown;;
        esac
        lock_status=ok
        return 0
    fi
    lock_status=invalid
    case "$action" in
        unlock) [ -z "$pci$arfcn" ] || return 1;;
        lock)
            case "$rat" in
                1)
                    case "$scs" in 0|1|2|3|4) ;; *) return 1;; esac
                    domain=common/5g
                    value="$pci,$arfcn,$((15 << scs)),$band";;
                0) domain=common/4g; value="1,$arfcn,$pci";;
                *) return 1;;
            esac
            case "$value" in ''|*[!0-9,]*) return 1;; esac
            [ "$(m01_parse "$(printf '+QNWLOCK: "%s",%s\nOK' "$domain" "$value")" "$domain")" = "$value" ] || return 1
            case "$en_boot_hook" in
                1)
                    lock_status=identity_unknown
                    sim=$(m01_sim) || return 1
                    cmd="AT+QNWLOCK=\"$domain\",$value";;
                0) ;;
                *) return 1;;
            esac;;
        *) return 1;;
    esac
    lock_status=state_failed
    rm -f "$stamp.ok" || return 1
    printf '%s\n' "$token" > "$stamp.attempt" || return 1
    if [ "$action" = unlock ]; then
        # Cancel the saved replay first. A later radio timeout must not re-arm it.
        lock_status=cancel_failed
        if uci -q get "qmodem.$section.lockcell_boot_hook_sim_id" >/dev/null; then
            sim=$(m01_sim) || sim=""
        fi
        m01_current || return 1
        m01_cell_config "$section" "" "$sim" cancel || rc=$?
        case "$rc" in 0) saved=1;; 3) saved=0;; *) return 1;; esac
        if [ "$auto_reselect" = 1 ] && m01_current && before=$(m01_query common/5g) && [ "$before" != free ]; then
            had_nr=1
        fi
        m01_set_verify common/5g 0 && ok5=1
        m01_set_verify common/4g 0 && ok4=1
        [ "$ok5" = 1 ] || { lock_status=nr_unverified; return 1; }
        [ "$ok4" = 1 ] || { lock_status=lte_unverified; return 1; }
        verified=1
        if m01_observe; then
            case "$srv_rat" in
                NR|ENDC) camp_status=nr_camped;;
                LTE) camp_status=fallback_lte;;
                SEARCH) camp_status=searching;;
                *) camp_status=unknown;;
            esac
        fi
    else
        lock_status=unverified
        m01_set_verify "$domain" "$value" || return 1
        verified=1
        lock_status=save_failed
        m01_current || return 1
        if [ -n "$cmd" ]; then
            [ "$(m01_sim)" = "$sim" ] || return 1
            m01_cell_config "$section" "$cmd" "$sim" || return 1
            saved=1
        else
            if uci -q get "qmodem.$section.lockcell_boot_hook_sim_id" >/dev/null; then
                sim=$(m01_sim) || sim=""
            fi
            m01_cell_config "$section" "" "$sim" cancel || rc=$?
            case "$rc" in 0) saved=1;; 3) saved=0;; *) return 1;; esac
        fi
        if m01_observe; then
            if m01_target_matched "$rat" "$pci" "$arfcn"; then
                camp_status=matched
            elif [ "$rat" = 1 ] && [ "$srv_rat" = LTE ]; then
                camp_status=fallback_lte
            elif [ "$srv_rat" = NR ] || [ "$srv_rat" = ENDC ]; then
                camp_status=other_nr
            elif [ "$srv_rat" = LTE ]; then
                camp_status=other_lte
            elif [ "$srv_rat" = SEARCH ]; then
                camp_status=searching
            else
                camp_status=unknown
            fi
        fi
    fi
    m01_current || { m01_reset_serving; camp_status=unknown; lock_status=state_failed; return 1; }
    if [ "$srv_rat" = NR ]; then
        [ -n "$sim" ] || sim=$(m01_sim_fast "$section" "$srv_plmn" 2>/dev/null) || sim=""
        [ -z "$sim" ] || m01_record_sa_vars "$section" "$sim" || :
    fi
    printf '%s\n' "$token" > "$stamp.ok" || { lock_status=state_failed; return 1; }
    [ "$saved" = 1 ] || { lock_status=policy_preserved; return 1; }
    lock_status=ok
}
