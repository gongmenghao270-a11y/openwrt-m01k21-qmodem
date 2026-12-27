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
