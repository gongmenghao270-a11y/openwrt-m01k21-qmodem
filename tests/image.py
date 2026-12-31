"""Verify the actual sysupgrade image without executing its binaries."""
from pathlib import Path
from hashlib import sha256
import json, re, struct, subprocess as sp, sys, tempfile, zlib

repo = Path(__file__).resolve().parents[1]
image = Path(sys.argv[1])
b = image.read_bytes()
assert 0 < len(b) <= 15936*1024
assert b[:4] == bytes.fromhex('27051956')
o = 64 + int.from_bytes(b[12:16],'big')
assert zlib.crc32(b[:4]+bytes(4)+b[8:64]) == int.from_bytes(b[4:8],'big')
assert zlib.crc32(b[64:o]) == int.from_bytes(b[24:28],'big')
assert b[o:o+4] == b'hsqs'
j = len(b)
for _ in range(2):
    magic, crc, flags, size = struct.unpack_from('>IIII',b,j-16)
    assert magic == 0x46577830 and 24 < size < j
    assert crc == (zlib.crc32(b[:j-16]) ^ 0xffffffff)
    if flags:
        meta = json.loads(b[j-size+8:j-16])
        break
    j -= size
assert 'mesh,mk01k21' in meta.get('new_supported_devices',meta['supported_devices'])
js = 'www/luci-static/resources/view/qmodem/config_advanced.js'
overlay = repo/'files'
files = [str(p.relative_to(overlay)) for p in overlay.rglob('*') if p.is_file()]
scripts = {'etc/init.d/qmodem_init':'M01_SCAND_ONLY',
           'etc/hotplug.d/usb/20-modem-usb':'slot#usb',
           'usr/share/qmodem/modem_scan.sh':'M01_SCAND_ONLY=1','usr/share/qmodem/modem_dial.sh':'pin_fail_guard_',
           'usr/sbin/qmodem-settings':'m01_boot',
           'usr/share/qmodem/vendor/quectel.sh':'m01_manual',
           'usr/share/qmodem/modem_util.sh':'m01-cell.sh',
           'usr/libexec/rpcd/qmodem':'m01_scan'}
with tempfile.TemporaryDirectory() as tmp:
    root = Path(tmp)/'root'
    sp.run(['unsquashfs','-no-progress','-o',str(o),'-d',root,image,js,
            'usr/lib/opkg/status',*files,*scripts],check=True,stdout=sys.stderr)
    status = (root/'usr/lib/opkg/status').read_text()
    installed = {}
    for paragraph in status.strip().split('\n\n'):
        fields = dict(re.findall(r'^([A-Za-z0-9-]+): (.*)$',paragraph,re.M))
        if fields.get('Status','').endswith(' installed'):
            assert fields['Package'] not in installed
            installed[fields['Package']] = fields['Version']
    for pkg in ['kernel','qmodem','qmodem-settings','qmodem-smsd','luci-app-qmodem-next','quectel-CM-5G-M']:
        assert pkg in installed, pkg
    for f in files:
        assert (root/f).read_bytes()==(overlay/f).read_bytes(),f
    for f,marker in scripts.items():
        assert marker in (root/f).read_text(),f
    rc2 = {
        'usr/share/qmodem/modem_dial.sh': ['m01_cpin_is', 'm01_prepare_log', 'm01_sync_dns', 'network.pending', 'm01_ifup'],
        'usr/sbin/qmodem-settings': ['wait_for_cell', 'direct-degraded'],
        'usr/share/qmodem/vendor/quectel.sh': ['nr_free', 'lte_free', 'auto_reselect', 'rf_status', 'serving_cell', 'boot_hook_bound', 'nr_job', 'identity_unknown', 'm01_emit_ledger', 'm01_tap_serving', 'qscan_age'],
        'usr/share/qmodem/m01-cell.sh': ['m01_parse_serving', 'm01_rf_cycle', 'camp_status', 'nr5g_disable_mode', 'm01_ledger_upsert', 'm01_sim_fast', 'm01_norm_iccid', 'm01_post_scan_recover'],
        'usr/bin/m01k21-scan-5g': ['validate_nr', '185', '(exec </dev/null >/dev/null 2>&1; scan) &', 'm01_post_scan_recover'],
        'usr/share/qmodem/m01-live.sh': ['m01_expire_live', 'nr5g_meas_info'],
        js: ['liveRows', 'scsConflict', 'nr_job', 'cellRows', 'boot_hook_saved', 'cancel_failed', 'nr_free', 'lte_free', 'mergeNrCells', 'evaluateLockMatch', 'auto_reselect', 'rf_unverified', 'isUnverifiedInferred', 'formatHistoryAge', 'plmnGroup'],
    }
    for name, markers in rc2.items():
        data = (root/name).read_text()
        for marker in markers:
            assert marker in data, (name, marker)
    print('Image SHA256:',sha256(b).hexdigest())
    print('Image bytes:',len(b),'Partition margin:',15936*1024-len(b))
    print('=== Script SHA256 ===')
    for f in sorted([js,*files,*scripts]):
        print(sha256((root/f).read_bytes()).hexdigest(), f)
    print('=== Installed packages from SquashFS (%d) ===' % len(installed))
    for k,v in sorted(installed.items()):
        print('Package:',k)
        print('Version:',v)
        print()
