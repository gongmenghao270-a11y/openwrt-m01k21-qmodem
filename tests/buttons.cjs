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
