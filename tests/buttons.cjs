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

const nr = {rat:'NR',mode:'NR5G-SA',band:'41',pci:'969',arfcn:'504990',scs:'30',plmn:'460-00'};
const snap = {NR:[{...nr,scs:'1',neighbourcell:'NR5G n41 (460-00/460-15)'}]};
assert.equal(page.cellRows(snap,nr).NR.length,1);
assert.equal(page.cellRows({}, {...nr,scs:'15',pci:0}).NR[0].scs,'0');
assert.equal(page.cellRows({}, {...nr,scs:''}).NR[0].scs,'');
const moved = page.cellRows(snap,{...nr,pci:'870',arfcn:'533070'});
assert.deepEqual(Array.from(moved.NR.filter(c=>c.is_serving), c=>c.pci), ['870']);
assert(!page.cellRows(snap,unlock.serving_cell).NR.some(c=>c.is_serving));
const ids = {}, calls = [], timers = [];
context.E = (tag, attrs, text) => {
    const obj = {tag, attrs, text, style:{}, isConnected:true, children:[],
        getClientRects:()=>[1], appendChild(child){this.children.push(child);}};
    if (attrs && attrs.id) ids[attrs.id] = obj;
    return obj;
};
context.dom = {content:(el, child)=>{el.children = [child];}};
context.document = {hidden:false};
let pulse;
context.setInterval = fn => { pulse=fn; return 1; };
context.clearInterval = () => {};
const measured = page.liveRows({}, {NR:[{arfcn:'504990',pci:'809'},{arfcn:'504990',pci:'969'},{arfcn:'533070',pci:'969'}]}, nr);
assert.equal(measured.NR.length,2);
assert.equal(measured.NR[1].arfcn,'533070');
assert(!measured.NR[0].scs);

context.clearTimeout = () => {};
context.setTimeout = cb => timers.push(cb);
let current = nr;
context.qmodem = {getNeighborCell: async (id, mode) => {
    calls.push(mode);
    if (mode === 'start') return {neighborcell:{nr_scanning:true,nr_job:'123-10'}};
    return {neighborcell:{...snap,nr_state:'ready',lockcell_status:{NR:'unlock'},serving_cell:current}};
}};
const tick = () => new Promise(resolve=>setImmediate(resolve));
(async () => {
    page.createNeighborCellTab({id:'test'});
    await tick();
    const fields = page.neighborCellInputs.test;
    assert.equal(fields.status.rows[0].pci, '969');
    assert.deepEqual(calls, ['live']);
    current = {...nr, scs:'15'};
    ids.scan_neighbor_test.attrs.click();
    await tick();
    timers.shift()();
    await tick();
    assert.deepEqual(calls,['live','start','poll:123-10']);
    assert.equal(fields.status.rows.length,2);
    assert(fields.status.rows.every(c => c.conflict));
    const copy = c => page.createNeighborCellRow({id:'test'}, 'NR', c, 1).children[2].children[0];
    assert(fields.status.rows.every(c => copy(c).disabled));
    const lowBand = page.cellRows({}, {...nr,band:'28',pci:0,scs:'15',arfcn:'154570'}).NR[0];
    copy(lowBand).attrs.click();
    assert.equal(fields.pci.value,'0');
    assert.equal(fields.scs.value,'0');
    context.document.hidden = true;
    pulse();
    timers.shift()();
    await tick();
    assert.equal(calls.length,3);
    assert(!ids.scan_neighbor_test.disabled);
    context.document.hidden = false;
    pulse();
    await tick();
    assert.equal(calls[3], 'live:123-10');
    assert.equal(calls.length,4);
    console.log('RC6: live view resumes without QSCAN');
    console.log('RC5: serving, SCS conflict, explicit scan, job polling and hidden tab passed');
})().catch(e => {console.error(e); process.exitCode = 1;});
