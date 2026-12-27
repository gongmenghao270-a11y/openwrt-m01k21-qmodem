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
    helper = (overlay/'usr/share/qmodem/m01-cell.sh').read_text()
    (wd/'cell').write_text(helper.replace('/var/run/qmodem','.').replace('/var/lock','.'))
    exercise((repo/'tests/cell.sh').read_text())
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
''')
    network = slice_code('m01_relay_owned()', 'flush_if()').replace('/etc/init.d/','mock_')
    exercise(network+r'''
qmodem_config_lock(){ :; }; qmodem_config_unlock(){ :; }; qmodem_interface_owned(){ :; }
qmodem_wan_zone(){ echo wan; }; m_debug(){ :; }; set_led(){ :; }
cleanup_bridge_passthrough(){ :; }; append_to_fw_zone(){ :; }; ifup(){ echo "ifup $1" >> ops; }
remove_from_fw_zone(){ echo "remove $2" >>ops; }; ubus(){ echo "$*" >>ops; }
mock_firewall(){ :; }; mock_odhcpd(){ :; }; mock_network(){ :; }
uci(){
    [ "$1" != -q ] || shift
    case "$1" in
        get) case "$2" in
             network.sim|network.simv6) [ "$old" = dual ] && echo interface;;
             network.sim.modem_config) echo sim;; network.sim.proto) echo dhcp;; network.sim.metric) echo 10;;
             network.sim.ifname|network.sim.device) echo wwan0_1;;
             esac;;
        set|delete|del) echo "$*" >> ops;;
    esac
}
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
pdp_type=invalid
if set_if || [ -s ops ]; then exit 1; fi
echo 'PDP: v6, dual, v4 removal, invalid type passed'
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
