#!/bin/sh
# Run only under tests/regression.py, which supplies a private scratch directory.
set -e
. ./cell
sleep(){ :; }
logger(){ :; }
m01_renew(){ return 0; }
m01_token(){ echo "slot:$epoch"; }
epoch=1
config_section=sim
action=lock rat=1 scs=1 pci=822 arfcn=633984 band=78 en_boot_hook=1
nr=free lte=free
iccid=12345678901234567890
mode=0
custom=''
failure=0
m01_tx(){
    echo "$1" >> history
    case "$1" in
        AT+QCCID) echo "+QCCID: $iccid";;
        'AT+QNWLOCK="common/5g"')
            [ "$nr" != error ] || return 1
            [ "$nr" = free ] || echo "+QNWLOCK:\"common/5g\",$nr";;
        'AT+QNWLOCK="common/4g"') echo "+QNWLOCK: \"common/4g\",$lte";;
        'AT+QNWLOCK='*,*)
            echo "$1" >> writes
            [ "$failure" != 1 ] || { echo ERROR; return; };;
        *) return 1;;
    esac
    echo OK
}
uci(){
    case "$3" in
        *.lockcell_boot_hook_enabled) echo "$mode";;
        *.lockcell_boot_hook_at_cmds) echo "$target";;
        *.lockcell_boot_hook_sim_id) echo "$binding";;
        *.post_init_at_cmds) echo "$custom";;
        *) return 1;;
    esac
}
m01_cell_config(){ [ "$no_save" != 1 ] || return 1; echo "$2" >> saved_cmds; }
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
