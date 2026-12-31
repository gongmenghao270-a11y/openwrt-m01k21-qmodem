#!/bin/sh
# Run only under tests/regression.py, which supplies a private scratch directory.
set -e
. ./cell
sleep(){ :; }
logger(){ :; }
m01_renew(){ return 0; }
m01_token(){ echo "slot:$epoch"; }
epoch=1
at_port=/dev/ttyUSB2
echo 1 > cfun
config_section=sim
action=lock rat=1 scs=1 pci=822 arfcn=633984 band=78 en_boot_hook=1
nr=free lte=free
iccid=12345678901234567890
mode=0
custom=''
failure=0
printf '%s\n' '+QENG: "servingcell","NOCONN","NR5G-SA","TDD", 460,00,3914D4014,969,720125,504990,41,12,-83,-12,22,1,-' > mock_serving
disable_sa=0
mode_pref_reply='+QNWPREFCFG: "mode_pref",LTE:NR5G'
after_cfun1_serving=''
m01_tx(){
    echo "$1" >> history
    case "$1" in
        AT+QCCID) echo "+QCCID: $iccid";;
        'AT+QNWLOCK="common/5g"')
            if [ "$epoch" = 17 ] && [ -f unlocked ]; then echo OK; return; fi
            [ "$nr" != error ] || return 1
            [ "$nr" = free ] || echo "+QNWLOCK:\"common/5g\",$nr";;
        'AT+QNWLOCK="common/4g"') echo "+QNWLOCK: \"common/4g\",$lte";;
        'AT+QNWLOCK='*,*)
            echo "$1" >> writes
            if [ "$epoch" = 17 ] && [ "$1" = 'AT+QNWLOCK="common/5g",0' ]; then touch unlocked; fi
            [ "$failure" != 1 ] || { echo ERROR; return; };;
        'AT+QENG="servingcell"')
            cat mock_serving;;
        'AT+QNWPREFCFG="mode_pref"')
            echo "$mode_pref_reply";;
        'AT+QNWPREFCFG="nr5g_disable_mode"') echo "+QNWPREFCFG: \"nr5g_disable_mode\",$disable_sa";;
        'AT+CPIN?') echo '+CPIN: READY';;
        'AT+CFUN?') echo "+CFUN: $(cat cfun)";;
        AT+CFUN=4)
            echo "$1" >> rf_ops
            echo 4 > cfun
            [ "$lost_close" != 1 ] || return 1;;
        AT+CFUN=1)
            echo "$1" >> rf_ops
            [ "$blocked" != 1 ] || return 1
            echo 1 > cfun
            [ "$lost_open" != 1 ] || return 1
            [ -z "$after_cfun1_serving" ] || printf '%s\n' "$after_cfun1_serving" > mock_serving;;
        *) return 1;;
    esac
    echo OK
}
uci(){
    case "$3" in
        *.at_port) echo "$at_port";;
        *.lockcell_boot_hook_enabled) echo "$mode";;
        *.lockcell_boot_hook_at_cmds) echo "$target";;
        *.lockcell_boot_hook_sim_id) [ -n "$binding" ] && echo "$binding" || return 1;;
        *.post_init_at_cmds) echo "$custom";;
        *) return 1;;
    esac
}
m01_cell_config(){
    [ "$no_save" != 1 ] || return 1
    if [ "$4" = cancel ] && [ -n "$binding" ] && [ "$3" != "$binding" ]; then
        return 3
    fi
    echo "$2" >> saved_cmds
}
check(){ "$@" || { echo "Failed assertion $*" >&2; exit 1; }; }
manual(){ verified=0 saved=0; m01_manual 5>guard || :; check test "$lock_status" = "$1"; }
check test "$(m01_parse "$(printf 'AT+QNWLOCK="common/5g"\r\nOK\r\n')" common/5g)" = free
check test "$(m01_parse "$(printf '+QNWLOCK: "common/5g",0,633984,30,78\nOK\n+CEREG: 1')" common/5g)" = '0,633984,30,78'
for msg in '' 'ERROR' 'OK\nOK' 'BUSY\nOK' 'OK\nTIMEOUT' 'OK\nunexpected' \
    '+QNWLOCK: "common/4g",0\nOK' '+QNWLOCK: "common/5g",1,2\nOK' \
    '+QNWLOCK: "common/5g",1,2,30,78\n+QNWLOCK: "common/5g",0\nOK'; do
    if m01_parse "$(printf '%b' "$msg")" common/5g; then echo "Accepted $msg"; exit 1; fi
done
nr=822,633984,15,78
manual unverified
rat=0 pci=12 arfcn=321 lte=1,321,123
manual unverified
pci='' arfcn=''
manual invalid
action=unlock nr=free
manual lte_unverified
check test "$saved:$ok5:$ok4" = 1:1:0
check test -z "$(cat saved_cmds)"
no_save=1
: > writes
manual cancel_failed
check test ! -s writes
no_save=0
lte=0
manual ok
check test "$saved" = 1
action=lock rat=1 pci=0 arfcn=633984 nr=0,633984,30,78
manual ok
target=$(tail -1 saved_cmds)
check test "$target" = 'AT+QNWLOCK="common/5g",0,633984,30,78'
no_save=1
manual save_failed
check test "$verified:$saved" = 1:0
no_save=0
: > writes
boot(){ m01_boot sim || :; }
boot
check test ! -s writes
epoch=2 nr=free
boot; boot
check test ! -s writes
epoch=3 nr=error
boot; boot
check test ! -s writes
epoch=4 nr=822,633984,15,78
boot; boot
check test "$(cat writes)" = 'AT+QNWLOCK="common/5g",0'
check test "$(cat ./m01-sim.ok)" != slot:4
: > writes
mode=1 epoch=5 binding=""
boot
epoch=6 binding=$(m01_sim)
iccid=12345678901234567891
boot
epoch=7 custom=QNWLOCK iccid=12345678901234567890
boot
check test ! -s writes
epoch=8 custom='' nr=free
boot; boot
check test "$(cat writes)" = "$target"
epoch=9 nr=0,633984,30,78
boot
check test "$(cat ./m01-sim.ok)" = slot:9
check test "$(cat writes)" = "$target"
echo "cell: parse, manual, readback, SIM binding, no replay, residual recovery passed"

# A temporary precondition can be retried, a written attempt cannot.
mode=0 epoch=10 nr=free
waits=0
delayed(){ waits=$((waits+1)); exec 4>&-; }
exec 4>./m01-cell.lock
flock -n 4
m01_boot sim delayed
check test "$waits" = 1
check test "$(cat ./m01-sim.ok)" = slot:10
epoch=11
swapped(){ epoch=12; exec 4>&-; }
exec 4>./m01-cell.lock
flock -n 4
if m01_boot sim swapped; then exit 1; fi
check test "$(cat ./m01-sim.attempt)" = slot:10
echo 'cell: bounded boot retry and changed enumeration passed'

# RC3 3.1: action lock busy -> 2nd lease acquire fails -> 3rd lease acquire succeeds -> checked once.
epoch=13 nr=free
lease_tries=0
flaky_lease(){
    lease_tries=$((lease_tries + 1))
    if [ "$lease_tries" = 1 ]; then
        exec 4>&-
        return 1
    fi
    return 0
}
exec 4>./m01-cell.lock
flock -n 4
m01_boot sim flaky_lease
check test "$lease_tries" = 2
check test "$(cat ./m01-sim.ok)" = slot:13

epoch=14
always_busy_lease(){ exec 4>&-; return 1; }
exec 4>./m01-cell.lock
flock -n 4
rc=0
m01_boot sim always_busy_lease || rc=$?
check test "$rc" = 75
check test "$(cat ./m01-sim.attempt)" != slot:14
echo 'cell: RC3 transient lease re-acquire retry and unacquired rc=75 passed'

# RC3 3.2: SIM B temporary lock (en_boot_hook=0) preserves SIM A's saved boot policy.
iccid=12345678901234567890
binding=$(m01_sim)
iccid=99999999999999999999
epoch=15 action=lock rat=1 scs=1 pci=969 arfcn=504990 band=41 en_boot_hook=0 auto_reselect=0
nr=969,504990,30,41
manual policy_preserved
check test "$verified:$saved" = 1:0
binding=""

# RC3: m01_parse_serving + smart 5G auto_reselect (same-cell 0 RF cycle vs LTE fallback RF recovery)
sa_srv='+QENG: "servingcell","NOCONN","NR5G-SA","TDD", 460,00,3914D4014,969,720125,504990,41,12,-83,-12,22,1,-'
check test "$(m01_parse_serving "$(printf '%s\nOK\n' "$sa_srv")")" = 'NR|NR5G-SA|41|504990|969|30|-83|-12|22|460-00'
lte_srv='+QENG: "servingcell","NOCONN","LTE","TDD",460,00,7F07B83,43,38950,40,5,5,7212,-81,-7,-54,18,0,-,46'
check test "$(m01_parse_serving "$(printf '%s\nOK\n' "$lte_srv")")" = 'LTE|LTE|40|38950|43||-81|-7|18|460-00'
endc_srv=$(printf '+QENG: "servingcell","NOCONN"\n+QENG: "LTE","FDD",460,01,1A2B3C,188,1850,3,5,5,1234,-88,-10,-58,14,0,-,30\n+QENG: "NR5G-NSA",460,01,822,-85,19,-11,627264,78,12,1')
check test "$(m01_parse_serving "$(printf '%s\nOK\n' "$endc_srv")")" = 'ENDC|NR5G-NSA|78|627264|822|30|-85|-11|19|460-01'

printf '%s\n' "$sa_srv" > mock_serving
: > rf_ops
auto_reselect=1 action=lock rat=1 scs=1 pci=969 arfcn=504990 band=41 en_boot_hook=0 nr=969,504990,30,41
manual ok
check test ! -s rf_ops
check test "$reselected:$camp_status" = 0:matched

# RC5: a different SCS alone, NSA or disabled SA must never cycle RF.
echo "$sa_srv" | sed 's/,1,-$/,0,-/' > mock_serving
manual ok
check test ! -s rf_ops
printf '%s\n' "$endc_srv" > mock_serving
manual ok
check test ! -s rf_ops
printf '%s\n' "$lte_srv" > mock_serving
disable_sa=1
manual ok
check test ! -s rf_ops
disable_sa=0
printf '%s\n' "$lte_srv" > mock_serving
after_cfun1_serving="$sa_srv"
: > rf_ops
manual ok
check test "$reselected:$camp_status" = 1:matched
check test "$(wc -l < rf_ops)" = 2

printf '%s\n' "$lte_srv" > mock_serving
after_cfun1_serving="$lte_srv"
epoch=16
pci=870 arfcn=533070 nr=870,533070,30,41
: > rf_ops
manual ok
check test "$reselected:$camp_status" = 1:fallback_lte

epoch=17
action=unlock pci='' arfcn='' nr=free lte=0
printf '%s\n' "$lte_srv" > mock_serving
after_cfun1_serving="$sa_srv"
: > rf_ops
manual ok
check test "$reselected:$camp_status" = 0:fallback_lte
check test ! -s rf_ops
# Emulate an actual NR lock disappearing on unlock.
nr=870,533070,30,41
rm -f unlocked
manual ok
check test "$reselected:$camp_status" = 1:nr_camped

action=reselect
printf '%s\n' "$lte_srv" > mock_serving
after_cfun1_serving="$sa_srv"
: > rf_ops
manual ok
check test "$reselected:$camp_status" = 1:nr_camped
echo 'cell: RC3 cross-SIM preserve, servingcell parser, and smart 5G reselection passed'

lost_close=1 lost_open=1
: > rf_ops
manual ok
check test "$rf_status:$(cat cfun)" = restored:1
check test "$(wc -l < rf_ops)" = 2
blocked=1
: > rf_ops
manual reselect_failed
check test "$rf_status:$srv_rat" = rf_unverified:
check test "$(wc -l < rf_ops)" = 4
: > rf_ops
manual reselect_failed
check test ! -s rf_ops
echo 1 > cfun
blocked=0
m01_rf_current(){ [ "$(cat cfun)" = 1 ]; }
manual reselect_failed
check test "$rf_status" = identity_changed
check test "$(wc -l < rf_ops)" = 1
echo 'RC4: no-op unlock, lost replies, bounded restoration, initial state and identity passed'

# RC7: zero-overhead cell_info serving tap, SIM-isolated ledger across USB re-enumeration, 64-cap and 15s cooldown
m01_rf_current(){ m01_current && [ "$at_port" = /dev/ttyUSB2 ]; }
epoch=20 iccid=12345678901234567890
: > history
n79_srv='+QENG: "servingcell","NOCONN","NR5G-SA","TDD", 460,00,39089400A,577,720125,723360,79,12,-92,-11,16,1,-'
m01_tap_serving sim "$(printf '%s\nOK\n' "$n79_srv")"
m01_tap_serving sim "$(printf '%s\nOK\n' "$sa_srv")"
check test "$(grep -c '^AT+QCCID$' history)" = 1
sim_a=$(m01_sim_fast sim 460-00)
check test "$(grep -c '^AT+QCCID$' history)" = 1
lf_a=$(m01_ledger_file sim "$sim_a")
check test "$(wc -l < "$lf_a")" = 2

# USB re-enumeration (epoch 20 -> 21) on same SIM A keeps ledger intact!
epoch=21
m01_tap_serving sim "$(printf '%s\nOK\n' "$sa_srv")"
check test "$(wc -l < "$lf_a")" = 2

# QSCAN multi-PLMN merge, PCI 0, serving ground-truth priority & conflict flag
cat > mock_qscan.nr <<'EOF'
+QSCAN: "NR5G",460,00,504990,809,-83,-11,37,1,240F93027,72F070,162,41,256,2,-
+QSCAN: "NR5G",460,15,504990,809,-83,-11,37,1,240F93027,72F070,162,41,256,2,-
+QSCAN: "NR5G",460,00,154570,0,-94,-11,26,0,24A996002,720125,160,28,69,2,-
+QSCAN: "NR5G",460,00,504990,969,-82,-11,39,0,3914D4014,720125,273,41,30,6,-
EOF
m01_record_qscan_file sim "$sim_a" mock_qscan.nr
grep -Fq "$(printf '504990\t809\t41\t1\t460-00/460-15\tqscan')" "$lf_a"
grep -Fq "$(printf '154570\t0\t28\t0\t460-00\tqscan')" "$lf_a"
# 969 was serving with scs=1, conflicting qscan scs=0 marks conflict=1 while preserving serving band/scs
grep -Fq "$(printf '504990\t969\t41\t1\t460-00\tserving')" "$lf_a"
awk -F'\t' '$1=="504990" && $2=="969" { exit ($8 != 1) }' "$lf_a"
# Subsequent real SA camp on 969 clears conflict back to 0
m01_uptime(){ echo 200; }
m01_tap_serving sim "$(printf '%s\nOK\n' "$sa_srv")"
awk -F'\t' '$1=="504990" && $2=="969" { exit ($8 != 0) }' "$lf_a"

# SIM hot-swap via SEARCH invalidates cache and isolates SIM B ledger
m01_tap_serving sim "$(printf '+QENG: "servingcell","SEARCH"\nOK\n')"
iccid=88888888888888888888
u_srv='+QENG: "servingcell","NOCONN","NR5G-SA","TDD", 460,01,123456789,822,111111,627264,78,12,-78,-10,24,1,-'
m01_tap_serving sim "$(printf '%s\nOK\n' "$u_srv")"
sim_b=$(m01_sim_fast sim 460-01)
lf_b=$(m01_ledger_file sim "$sim_b")
check test "$lf_a" != "$lf_b"
check test "$(wc -l < "$lf_b")" = 1
check test -f "$lf_a"

# 15s cooldown check: <15s triggers cooldown, >=15s permits reselect
echo 1 > cfun
lost_close=0 lost_open=0 blocked=0
now_val=300
m01_uptime(){ echo "$now_val"; }
printf '290 slot:21\n' > ./m01-sim.rf
action=lock rat=1 scs=1 pci=809 arfcn=504990 band=41 en_boot_hook=0 auto_reselect=1 nr=809,504990,30,41
printf '%s\n' "$lte_srv" > mock_serving
manual ok
check test "$rf_status:$reselected" = cooldown:0
now_val=306
after_cfun1_serving='+QENG: "servingcell","NOCONN","NR5G-SA","TDD", 460,00,3914D4015,809,720125,504990,41,12,-85,-11,20,1,-'
manual ok
check test "$rf_status:$reselected:$camp_status" = restored:1:matched
echo 'RC7: SIM-scoped ledger, zero-AT tap, multi-PLMN merge, conflict resolution and 15s cooldown passed'

# v1.0.7 Final: hex ICCID (Mobile/CBN/IoT), BCD filler F normalization, CFUN=4 OK confirmation, post-QSCAN SA recovery & ledger RSRP
check test "$(m01_norm_iccid '898604a21023f0123456')" = '898604A21023F0123456'
check test "$(m01_norm_iccid '8986012345678901234f')" = '8986012345678901234'
check test "$(m01_norm_iccid '8986012345678901234')" = '8986012345678901234'
iccid='898604A21023F0123456'
hex_sim=$(m01_sim)
check test "${#hex_sim}" = 64

# Ledger stores reference RSRP/RSRQ (cols 9 & 10)
awk -F'\t' '$1=="504990" && $2=="809" { exit ($9 != "-83" || $10 != "-11") }' "$lf_a"

# CFUN=4 returning OK marks observed=1 even if first CFUN? poll after CFUN=4 is transient unknown
now_val=340
echo 1 > cfun
rm -f first_poll_done
m01_cfun(){
    if [ "$(cat cfun)" = 4 ] && [ ! -f first_poll_done ]; then
        touch first_poll_done
        return 1
    fi
    cat cfun
}
action=reselect
printf '%s\n' "$lte_srv" > mock_serving
after_cfun1_serving="$sa_srv"
manual ok
check test -f first_poll_done
check test "$rf_status:$camp_status" = restored:nr_camped
# Restore standard m01_cfun
m01_cfun(){
    local raw
    raw=$(m01_tx 'AT+CFUN?') && m01_ok "$raw" || return 1
    printf '%s\n' "$raw" | awk '/^\+CFUN:/ {gsub(/[ \t\r]/,""); v=substr($0,7); n++}
        END { if (n!=1 || v!~/^[0-9]+$/) exit 1; print v }'
}

# Post-QSCAN 5G SA recovery: 4G-only IoT (pre_nr=0) never cycles RF; pre_nr=1 on NR never cycles; pre_nr=1 fallen to LTE recovers SA
now_val=380
: > rf_ops
printf '%s\n' "$lte_srv" > mock_serving
m01_post_scan_recover sim 0
check test ! -s rf_ops

printf '%s\n' "$sa_srv" > mock_serving
m01_post_scan_recover sim 1
check test ! -s rf_ops

printf '%s\n' "$lte_srv" > mock_serving
after_cfun1_serving="$n79_srv"
m01_post_scan_recover sim 1
check test "$(wc -l < rf_ops)" = 2
check test "$srv_rat:$srv_band" = NR:79
echo 'v1.0.7: hex ICCID, CFUN=4 OK observation, post-QSCAN SA recovery and ledger RSRP passed'
