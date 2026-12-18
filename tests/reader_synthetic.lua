-- Fully synthetic parser inputs. No game files or runtime engine calls.
package.path=arg[1]..'/Scripts/?.lua;'..package.path
local J,C,R=require('json'),require('containers'),require('registry')
local function read(path) local f=assert(io.open(path,'rb'));local s=f:read('*a');f:close();return s end
local f=J.decode(read(arg[2]))
local passed=0
local function pass(label) passed=passed+1;print('PASS '..label) end
local function rejects(fn,fragment)
    local ok,err=pcall(fn);assert(not ok,'Malformed synthetic input was accepted')
    if fragment then assert(tostring(err):find(fragment,1,true),tostring(err)) end
end
local expected='Item:DA_Item-Hyphen'
for _,version in ipairs({22,24}) do
    local bytes=read(f['registry'..version]);local records=R.read(bytes)
    assert(#records==1 and records[1].id==expected)
    for _,size in ipairs({0,15,23,40,#bytes-1}) do rejects(function() R.read(bytes:sub(1,size)) end) end
end
pass('synthetic registry v22/v24 identities and truncated input rejection')
rejects(function() R.read(read(f.bad_tags)) end,'Tag map')
pass('synthetic out-of-bounds registry tag map rejection')
for _,path in ipairs(f.formats) do
    local archive=C.pak(path);assert(#archive.registries==1)
    assert(archive.registries[1].data==read(f.registry24))
end
pass('independent synthetic pak v3/v8/v11 and zlib extraction')
for _,path in ipairs(f.utoc_formats) do
    local files=C.utoc(path);assert(#files==1 and C.package(files[1])=='/Game/Mods/Hyphen-Folder/DA_Item-Hyphen')
end
pass('synthetic IoStore v2/v8 directory inventories')
for _,path in ipairs(f.bad_utoc) do rejects(function() C.utoc(path) end) end
pass('encrypted/future/truncated/cyclic/partitioned synthetic IoStore rejection')
local function discover(paths)
    package.loaded.discovery=nil;TLC_GetPackageRecords=nil
    TLC_GetContainerPaths=function() return table.concat(paths,'\n') end
    local logs={};local entries,covered,candidates=require('discovery').collect(function(s) logs[#logs+1]=s end)
    return entries,covered,candidates,table.concat(logs,'\n')
end
local normal=discover(f['a-healthy']);assert(#normal==1 and normal[1].id==expected)
pass('synthetic registry/owner discovery accepts hyphens without JSON')
local combined={};for _,path in ipairs(f['z-broken']) do combined[#combined+1]=path end
for _,path in ipairs(f['a-healthy']) do combined[#combined+1]=path end
local entries,_,_,logs=discover(combined)
assert(#entries==1 and entries[1].id==expected and logs:find('SKIPPED MOD',1,true))
pass('corrupt synthetic provider does not stop later healthy discovery')
combined={};for _,label in ipairs({'a-healthy','b-overlap'}) do for _,path in ipairs(f[label]) do combined[#combined+1]=path end end
local entries,_,candidates,logs=discover(combined)
assert(#entries==1 and #candidates==2 and entries[1].provider:find('b-overlap',1,true))
assert(logs:find('MERGE SKIPPED',1,true))
pass('overlapping synthetic metadata retains fallback candidates and logs unsupported merging')
print(passed..' synthetic reader tests passed; no game inputs or game code')
