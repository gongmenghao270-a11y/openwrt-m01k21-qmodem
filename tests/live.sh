mkdir -p livecase && cd livecase || exit 1
. ../cell
. ../live
rows=$(m01_meas_rows <<'EOF'
+QNWCFG: "nr5g_meas_info",1,504990,0,-81,-11
+QNWCFG: "nr5g_meas_info",1,504990,0,-83,-11
+QNWCFG: "nr5g_meas_info",1,533070,0,-83,-11,19
+QNWCFG: "nr5g_meas_info",1,504990,1008,-83,-11
+QNWCFG: "nr5g_meas_info",1,504990,12,-140,-40
+QNWCFG: "nr5g_meas_info",1,0,12,-71,-11
+QNWCFG: "nr5g_meas_info",0
OK
EOF
)
[ "$rows" = "504990 0 -81 -11
533070 0 -83 -11" ] || exit 1
config_section=mock live_token=usb1
uci(){ echo /dev/ttyUSB2; }
m01_live_ready(){ [ "$live_token" = usb1 ]; }
json_add_string(){ echo "$2" >>live_states; }
m01_uptime(){ if [ -f expired ]; then echo 50; else echo 1; fi; }
sleep(){ command sleep 0.1; touch expired; }
m01_tx(){
    case "$1" in
        *',1') echo 1 >value; echo on >>writes;;
        *',0') echo 0 >value; echo off >>writes;;
        *) [ "$(cat value)" != 0 ] || echo '+QNWCFG: "nr5g_meas_info",0';;
    esac
    echo OK
}
echo 1 >value
m01_live_nr || exit 1
[ ! -e writes ] && grep -qx empty live_states || exit 1
echo 0 >value
m01_live_nr || exit 1
wait
grep -qx warming live_states && [ "$(cat writes)" = "on
off" ] && [ ! -e m01-mock.live ] || exit 1
echo 'RC6: NR parsing, empty data, original state and idle restore passed'
