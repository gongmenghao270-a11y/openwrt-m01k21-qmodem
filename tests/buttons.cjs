const fs = require('fs'), assert = require('assert'), vm = require('vm');
const src = fs.readFileSync(process.argv[2], 'utf8');
assert(!src.includes('\x08'));
const context = {view: {extend: x => x}, _: s => s};
const page = vm.runInNewContext('(function(){\n'+src+'\n})()', context);
const success = {action: 'lock',lock_status:'ok',verified:true,boot_hook_saved:true};
for (const action of ['lock','unlock']) {
    const r = {...success, action};
    assert(page.cellResult({result:r},action));
    for (const bad of [null, {}, 'OK', {verified:false}, {boot_hook_saved:false},
                        {lock_status:'unverified'}, {action:'wrong'}]) {
        const changed = bad && typeof bad === 'object' && Object.keys(bad).length;
        assert(!page.cellResult({result:changed ? {...r,...bad}:bad},action));
    }
}
console.log("LuCI: strict action/readback/save tests passed");

const notices = [];
context.E = (tag, message) => message;
context.ui = {addNotification: (_, message, kind) => notices.push({message, kind})};
page.showCellResult({result:{lock_status:'lte_unverified',nr_free:true,boot_hook_saved:true}},'unlock');
page.showCellResult({result:{lock_status:'cancel_failed'}},'unlock');
assert(notices.every(n => n.kind === 'error'));
assert(notices[0].message.includes('5G 已解锁') && notices[0].message.includes('4G 未确认'));
assert(notices[1].message.includes('未下发解锁'));
console.log('LuCI: partial unlock and cancelled operation distinguished');

// RC3: cross-SIM policy preservation, smart reselect outcomes, and multi-PLMN deduplication
notices.length = 0;
page.showCellResult({result:{action:'lock',lock_status:'policy_preserved',verified:true,boot_hook_saved:false}},'lock');
page.showCellResult({result:{action:'lock',lock_status:'ok',verified:true,boot_hook_saved:true,camp_status:'fallback_lte',serving_cell:{rat:'LTE',band:'40',arfcn:'38950',pci:'43'}}},'lock');
page.showCellResult({result:{action:'lock',lock_status:'ok',verified:true,boot_hook_saved:true,camp_status:'matched',reselected:true,serving_cell:{rat:'NR',mode:'NR5G-SA',band:'41',arfcn:'504990',pci:'969',scs:'30',rsrp:'-83'}}},'lock');
page.showCellResult({result:{action:'reselect',lock_status:'ok',verified:true,boot_hook_saved:true,camp_status:'nr_camped',reselected:true,serving_cell:{rat:'NR',mode:'NR5G-SA',band:'41',arfcn:'504990',pci:'969'}}},'reselect');
assert.strictEqual(notices[0].kind, 'warning');
assert(notices[0].message.includes('另一张 SIM 卡'));
assert.strictEqual(notices[1].kind, 'warning');
assert(notices[1].message.includes('未能接入') && notices[1].message.includes('LTE B40'));
assert.strictEqual(notices[2].kind, 'success');
assert(notices[2].message.includes('NR5G-SA n41') && notices[2].message.includes('自动重搜'));
assert.strictEqual(notices[3].kind, 'success');
assert(notices[3].message.includes('已驻留 5G'));

const merged = page.mergeNrCells([
    {is_serving:'1', neighbourcell:'NR5G-SA n41 (460-00)', arfcn:'504990', pci:'969', band:'41', scs:'1', rsrp:'-83', rsrq:'-11'},
    {neighbourcell:'NR5G n41 (460-00)', arfcn:'504990', pci:'969', band:'41', scs:'1', rsrp:'-82', rsrq:'-11'},
    {neighbourcell:'NR5G n41 (460-15)', arfcn:'504990', pci:'969', band:'41', scs:'1', rsrp:'-82', rsrq:'-11'},
    {neighbourcell:'NR5G n28 (460-00)', arfcn:'154570', pci:'447', band:'28', scs:'0', rsrp:'-94', rsrq:'-11'},
    {neighbourcell:'NR5G n28 (460-15)', arfcn:'154570', pci:'447', band:'28', scs:'0', rsrp:'-94', rsrq:'-11'}
]);
assert.strictEqual(merged.length, 2);
assert.strictEqual(merged[0].is_serving, '1');
assert.strictEqual(merged[0].neighbourcell, 'NR5G-SA n41 (460-00/460-15)');
assert.strictEqual(merged[1].neighbourcell, 'NR5G n28 (460-00/460-15)');

const lteMerged = page.mergeLteCells([
    {is_serving:'1', neighbourcell:'LTE B40', arfcn:'38950', pci:'43', rsrp:'-81'},
    {neighbourcell:'neighbourcell intra', arfcn:'38950', pci:'43', rsrp:'-81'},
    {neighbourcell:'neighbourcell intra', arfcn:'38950', pci:'315', rsrp:'-83'}
]);
assert.strictEqual(lteMerged.length, 2);
assert.strictEqual(lteMerged[0].is_serving, '1');

assert.strictEqual(page.evaluateLockMatch({NR:'locked',NR_PCI:'969',NR_Freq:'504990'}, {rat:'NR',pci:'969',arfcn:'504990'}).state, 'matched');
assert.strictEqual(page.evaluateLockMatch({NR:'locked',NR_PCI:'870',NR_Freq:'533070'}, {rat:'LTE',band:'40',pci:'43',arfcn:'38950'}).state, 'fallback_lte');
assert.strictEqual(page.evaluateLockMatch({NR:'unlock',LTE:'unlock'}, {rat:'NR',pci:'969',arfcn:'504990'}), null);
console.log('LuCI: RC3 multi-PLMN merge, match badge and smart reselect notices passed');

const unlock = {...success, action:'unlock', reselected:true, camp_status:'fallback_lte',
    serving_cell:{rat:'LTE',band:'40',pci:'43',arfcn:'38950'}};
page.showCellResult({result:unlock},'unlock');
assert(notices.at(-1).kind === 'warning' && notices.at(-1).message.includes('LTE B40'));
assert(!notices.at(-1).message.includes('恢复 5G'));
page.showCellResult({result:{...unlock,rf_status:'rf_unverified',lock_status:'policy_preserved',boot_hook_saved:false}},'unlock');
assert(notices.at(-1).kind === 'error' && notices.at(-1).message.includes('另一张 SIM'));
assert(notices.at(-1).message.includes('恢复未确认') && !notices.at(-1).message.includes('B40'));
const target = {NR:'locked',NR_PCI:'0',NR_Freq:'504990',NR_Band:'41',NR_SCS:'30'};
const serving = {rat:'NR',pci:'0',arfcn:'504990',band:'41',scs:'30'};
assert.equal(page.evaluateLockMatch(target,serving).state,'matched');
for (const diff of [{band:'78'},{scs:'15'}])
    assert.equal(page.evaluateLockMatch(target,{...serving,...diff}).state,'mismatch');
console.log('RC4: LTE after unlock, RF warnings and exact NR target passed');
