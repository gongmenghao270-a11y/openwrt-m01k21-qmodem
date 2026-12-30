"""Offline checks only. Never source a device entry point or touch a serial port."""
import re, shutil, subprocess as sp, sys, tempfile
from pathlib import Path

repo = Path(__file__).resolve().parents[1]
feed = Path(sys.argv[1]).resolve()
overlay = repo/'files'
lib = feed/'application/qmodem/files/usr/share/qmodem'
settings = feed/'application/qmodem_settings/files/usr/sbin/qmodem-settings'
js = feed/'luci/luci-app-qmodem-next/htdocs/luci-static/resources/view/qmodem/config_advanced.js'
dial = (lib/'modem_dial.sh').read_text()
busybox = shutil.which('busybox')
assert busybox
for f in [*overlay.glob('usr/bin/m01*'),overlay/'usr/share/qmodem/m01-cell.sh',settings,
          lib/'modem_hook.sh',lib/'modem_util.sh',lib/'generic.sh',lib/'modem_dial.sh',lib/'vendor/quectel.sh',
          feed/'application/qmodem/files/usr/libexec/rpcd/qmodem']:
    sp.run([busybox,'ash','-n',f], check=True)
assert 'sms_auto_delete_from_sim", "0"), "1") == 0' in (feed/'application/qmodem_smsd/src/main.c').read_text()
assert 'apply_mode &&' in (feed/'application/qmodem_smsd/src/main.c').read_text()
if shutil.which('node'):
    sp.run(['node',repo/'tests/buttons.cjs',js],check=True)
with tempfile.TemporaryDirectory() as folder:
    wd = Path(folder)
    def exercise(code):
        sp.run([busybox,'ash','-c',code],cwd=wd,timeout=20,check=True)
    def slice_code(start,end):
        return dial[dial.index(start):dial.index(end,dial.index(start))]
    init = (feed/'application/qmodem/files/etc/init.d/qmodem_init').read_text()
    wrapper = (lib/'modem_scan.sh').read_text()
    hotplug = (feed/'application/qmodem/files/etc/hotplug.d/usb/20-modem-usb').read_text()
    (wd/'usb').write_text(hotplug.replace('/usr/share/qmodem/modem_scan.sh', 'request'))
    (wd/'wrapper').write_text(wrapper.replace('/usr/bin/modem_scanc','client')
        .replace('[ -x /etc/init.d/qmodem_init ]','true').replace('/etc/init.d/qmodem_init start','start'))
    exercise(init.replace('. $IPKG_INSTROOT/lib/functions.sh','') + '''
config_load(){ :; }
config_get(){ eval "$1=$4"; }
config_foreach(){ :; }
_start_scand(){ echo daemon >> events; }
_scan_usb(){ echo scan >> events; }
start(){ start_service; }
client(){ if [ -z "$miss" ]; then miss=1; return 2; fi; echo "$*" >> events; }
sleep(){ :; }
uci(){ echo 0; }
logger(){ :; }
request(){ echo "$2" >> slots; }
for slot in usb1 usb12 2-1 2-1.3; do
    ( DEVNUM=1 ACTION=add DEVPATH=/usb2/$slot; . ./usb; wait )
done
[ "$(cat slots)" = "2-1
2-1.3" ] || exit 1
for slot in 2-1 2-2; do ( set -- add "$slot" usb 8; . ./wrapper ) & done
boot
wait
[ "$(grep -c '^scan$' events)" = 1 ] && [ "$(grep -c '^add .* usb 8$' events)" = 2 ] || exit 1
echo 'RC4: root hubs skipped, recovery keeps add and avoids duplicate boot scans'
''')
    helper = (overlay/'usr/share/qmodem/m01-cell.sh').read_text()
    (wd/'cell').write_text(helper.replace('/var/run/qmodem','.').replace('/var/lock','.'))
    exercise((repo/'tests/cell.sh').read_text())
    live = (overlay/'usr/share/qmodem/m01-live.sh').read_text()
    (wd/'live').write_text(live.replace('/var/run/qmodem','.').replace('/var/lock','.'))
    exercise((repo/'tests/live.sh').read_text())
    pin = slice_code('m01_pin_iccid()', 'get_platform_suggest_pdp_index()')
    exercise('. ./cell\n'+pin.replace('/etc/qmodem','./sim').replace('/var/lock','.')+r'''
sleep(){ :; }; sync(){ :; }; m_debug(){ :; }
cmd_util_quimslot_query(){ printf '+QUIMSLOT: 1\nOK\n'; }
cmd_dial_command(){ printf '+QCCID: 12345678901234567890\nOK\n'; }
config_get(){ bound=$card; }
cmd_dial_cpin_query(){ printf '+CPIN: %s\nOK\n' "$state"; }
cmd_dial_cpin_unlock(){ echo attempt >> tries; return 1; }
sim_slot=1
card=99999999999999999999 state='SIM PIN'
unlock_sim 1111 || :
card=12345678901234567890 state='SIM PIN2'
unlock_sim 1111 || :
[ ! -e tries ] || exit 1
state='SIM PIN'
for n in 1 2 3; do unlock_sim 1111 || :; done
[ "$(cat tries)" = attempt ] || exit 1
echo 'PIN: wrong SIM and PIN2 skipped, repeated failure guarded'
# Exercise the postcondition independently of transport failure.
for bad in 'SIM PIN\n+CPIN: READY' 'READY\n+CPIN: SIM PIN' 'READY\n+CPIN: READY' 'READY\nOK'; do
    if m01_cpin_is "$(printf '+CPIN: %b\nOK\n' "$bad")" READY; then exit 1; fi
done
cmd_dial_cpin_unlock(){ echo attempt >> tries; touch submitted; echo OK; }
cmd_dial_cpin_query(){
    if [ -f submitted ]; then printf '+CPIN: SIM PIN\n+CPIN: READY\nOK\n'
    else printf '+CPIN: SIM PIN\nOK\n'; fi
}
# Separate simulated card and matching binding.
card=12345678901234567891
cmd_dial_command(){ printf '+QCCID: %s\nOK\n' "$card"; }
for n in 1 2 3; do unlock_sim 1111 || :; done
[ "$(wc -l < tries)" = 2 ] || exit 1
m01_cpin_is "$(printf '+CPIN: READY\r\nOK\r\n')" READY || exit 1
echo 'PIN: conflicting replies never clear a pending attempt'
''')
    exercise(slice_code('m01_prepare_log()', 'check_dial_prepare()') + r'''
m_debug(){ echo "$1" >> simlog; }
i=0
while [ "$i" -lt 17280 ]; do m01_prepare_log missing; i=$((i + 1)); done
[ "$(wc -l < simlog)" = 144 ] || exit 1
m01_prepare_log ready
[ "$(tail -1 simlog)" = ready ] || exit 1
echo 'dial: 17280 identical SIM polls reduced to 144 log entries'
''')
    wait_loop = slice_code('    local prepare_last=', '    set_if || return 1')
    exercise(r'''
log_file=./wait.log
dd if=/dev/zero of="$log_file" bs=1024 count=256 2>/dev/null || exit 1
sleep(){ :; }; update_config(){ enable_dial=1; global_dial=1; }
check_dial_prepare(){ return 1; }
simulate(){
''' + wait_loop + r'''
}
simulate
[ ! -s "$log_file" ] || exit 1
echo 'dial: full log truncated before CM start'
''')
    network = slice_code('m01_relay_owned()', 'flush_if()').replace('/etc/init.d/','mock_')
    # Isolate network writes in the test scratch directory.
    network = network.replace('/tmp/m01-net', './m01-net')
    exercise(network+r'''
qmodem_config_lock(){ :; }; qmodem_config_unlock(){ :; }; qmodem_interface_owned(){ :; }
qmodem_wan_zone(){ echo wan; }; m_debug(){ :; }; set_led(){ :; }
cleanup_bridge_passthrough(){ :; }; append_to_fw_zone(){ :; }
remove_from_fw_zone(){ echo "remove $2" >>ops; }; ubus(){
    echo "$*" >>ops
    if [ "$2" = network.interface ] && [ "$3" = up ]; then
        echo "ifup $(echo "$4" | jq -r .interface)" >>ops
    fi
}
mock_firewall(){ :; }; mock_odhcpd(){ :; }; mock_network(){ :; }
uci(){
    [ "$1" != -q ] || shift
    [ "$1" != -t ] || shift 2
    case "$1" in
        commit) echo "commit $2" >>ops; [ "$2" != "$fail_commit" ];;
        changes) [ "$fake_pending" != "$2" ] || echo uncommitted; return 0;;
        get) case "$2" in
             network.sim.dns) echo "$existing_dns";;
             network.sim.m01_dns) echo "$owned_dns";;
             network.sim.peerdns) echo "$fake_peer";;
             network.sim|network.simv6) [ "$old" = dual ] && echo interface;;
             network.sim.modem_config) echo sim;; network.sim.proto) echo dhcp;; network.sim.metric) echo 10;;
             network.sim.ifname|network.sim.device) echo wwan0_1;;
             *) return 1;;
             esac;;
        set|delete|del|add_list) echo "$*" >> ops; [ "$2" != "$fail_write" ];;
    esac
}
MODEM_RUNDIR=.
mkdir sim_dir
modem_netcard=wwan0_1 manufacturer=quectel platform=qualcomm driver=qmi
interface_name=sim interface6_name=simv6 modem_config=sim metric=10 ra_master=0 extend_prefix=1
pdp_type=ipv6
set_if || exit 1
grep -qx 'set network.simv6.device=wwan0_1' ops || exit 1
grep -qx 'ifup simv6' ops || exit 1
if grep -Eq 'ifup sim$|set network.sim\.' ops; then exit 1; fi
: >ops
pdp_type=ipv4v6
set_if || exit 1
grep -qx 'set network.simv6.device=@sim' ops || exit 1
grep -qx 'set network.simv6.extendprefix=1' ops || exit 1
: >ops
old=dual pdp_type=ip
set_if || exit 1
grep -qx 'delete network.simv6' ops || exit 1
grep -qx 'remove simv6' ops || exit 1
grep -qx 'call network reload' ops || exit 1
: >ops
old= pdp_type=ip
set_if || exit 1
grep -qx 'remove simv6' ops || exit 1
: >ops
pdp_type=invalid
if set_if || [ -s ops ]; then exit 1; fi
echo 'PDP: v6, dual, v4 removal, invalid type passed'
old= pdp_type=ipv4v6 ra_master=1
for fail_commit in network firewall dhcp; do
    : >ops
    if set_if || grep -q '^ifup ' ops; then exit 1; fi
done
fail_commit=
fake_pending=network
: >ops
if set_if || grep -q '^commit ' ops; then exit 1; fi
fake_pending= fail_write=network.sim=interface
if set_if; then exit 1; fi
fail_write=
ubus(){ return 1; }
if set_if; then exit 1; fi
ubus(){ [ "$3" != up ]; }
if set_if; then exit 1; fi
ubus(){ :; }
set_if || exit 1
[ ! -e sim_dir/network.pending ] || exit 1
echo 'network: staging, pending edits, commit, reload, ifup and recovery passed'
old=dual pdp_type=ip ra_master=0
existing_dns=192.0.2.1 owned_dns=192.0.2.1 fake_peer=0 dns_list=192.0.2.2
: >ops
set_if && grep -qx 'add_list network.sim.dns=192.0.2.2' ops || exit 1
dns_list=
: >ops
set_if && grep -qx 'delete network.sim.peerdns' ops || exit 1
existing_dns=192.0.2.77
: >ops
set_if || exit 1
if grep -q 'network.sim.*dns' ops; then exit 1; fi
echo 'DNS: update, clear and manual override passed'
''')
    scan = (overlay/'usr/bin/m01k21-scan-5g').read_text()
    select = scan[scan.index('is_safe_secondary_port()'):scan.index('at_port="$MAIN_PORT"')]
    choose = scan[scan.index('PORT=""\nfor cand'):scan.index('publish()')]
    exercise(select + r'''
belongs_to_modem(){ return 0; }
is_held_by_daemon(){ [ "$1" = "$held" ]; }
busy(){ return 2; }
choose(){
''' + choose + r'''
}
for pair in '2 3' '3 2' '3 4' '2 4'; do
    set -- $pair; MAIN_PORT=$1; VALID_PORTS="$1 $2"; held=
    choose && [ "$PORT" = "$2" ] || exit 1
    held=$2
    if choose; then exit 1; fi
done
echo 'scan: four port pairs and busy cases passed'
''')
    exercise(scan[scan.index('validate_nr()'):scan.index('\nscan()')] + r'''
row='+QSCAN: "NR5G",460,00,723360,0,-96,-11,25,1,39089400A,720125,273,79,252,0,-'
verify() {
    printf '%b\r\n' "$2" > reply
    rc=0
    validate_nr reply > rows || rc=$?
    [ "$rc" = "$1" ] || { echo "invalid QSCAN classification $rc for $2"; exit 1; }
}
verify 0 "$row\r\nOK"
verify 3 OK
verify 4 "$row\n+QSCAN: truncated\nOK"
verify 1 "+QSCAN: truncated\nOK"
verify 1 "$row"
for err in 'ERROR' '+CME ERROR: 3' '+CMS ERROR: 500' 'NO CARRIER' 'OKAY' 'OK\nOK'; do
    verify 1 "$row\n$err"
done
echo 'RC5: terminal lines, malformed rows and PCI zero passed'
''')
    # Monotonic lifetime, generation and per-request isolation.
    poll = scan[scan.index('if [ "$mode" = --poll ]; then'):scan.index('sim="$3"')]
    exercise(r'''
cache=./simscan
mode=--poll
token=device
m01_uptime(){ echo 250; }
poll() (
''' + poll + r'''
)
check_poll() {
    echo "$1" > "$cache.state"
    [ "$(poll --poll sim job)" = "$2" ] || exit 1
}
check_poll 'running device job 100 hash' running
check_poll 'running device job 20 hash' timeout
check_poll 'ready device job 240 hash' ready
check_poll 'ready device job 100 hash' expired
check_poll 'ready old job 240 hash' expired
check_poll 'ready device previous 240 hash' expired
echo 'RC5: long scan, timeout, USB identity, job and cache lifetime passed'
''')
    # RC3: Verify command substitution returns immediately on --start while background scan holds FD 5 lock.
    start_block = scan[scan.index('if [ "$mode" = --start ]; then'):]
    exercise(r'''
mode=--start
job=test
scan(){ sleep 2; }
exec 5>./scan.lock
flock -n 5 || exit 1
t0=$(date +%s)
out=$(
''' + start_block + r'''
)
t1=$(date +%s)
[ "$out" = "running test" ] || exit 1
[ $((t1 - t0)) -le 1 ] || { echo "command substitution blocked for $((t1 - t0))s" >&2; exit 1; }
exec 5>&-
if flock -n ./scan.lock -c true 2>/dev/null; then
    echo "background scan lost lock early" >&2
    exit 1
fi
sleep 3
flock -n ./scan.lock -c true
echo 'scan: RC3 non-blocking command substitution and background lock retention passed'
''')
    reset = (overlay/'usr/bin/m01k21-modem-reset').read_text()
    (wd/'real/port/usbmisc/cdc-wdm0').mkdir(parents=True)
    (wd/'real/port/ttyUSB4').mkdir()
    (wd/'slot').symlink_to(wd/'real',target_is_directory=True)
    lines = [line for line in reset.splitlines() if line.strip().startswith(('REAL=$(','QMI_DEV="$(find','AT_CANDS="$(find'))]
    assert len(lines)==3
    exercise('MODEM_PATH=slot\n'+'\n'.join(lines)+r'''
[ -n "$AT_CANDS" ] && [ -n "$QMI_DEV" ] || exit 1
echo 'reset: real path behind symlink passed'
''')
