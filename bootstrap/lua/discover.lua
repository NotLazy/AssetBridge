-- Embedded data-only discovery. No addon code is evaluated.
local C=require('containers')
local R=require('registry_codec')
local J=require('json')
local B=require('binary')
local function lower(s) return s:lower() end
local function provider(s) return lower(s:gsub('%.[^.]+$','')) end
local function log(s) AB_Log(s) end
local supported={Item='/Script/Voyage.VoyageItem',Skill='/Script/Voyage.VoyageSkill'}
local owners,sources,covered,failed={},{},{},{}
local function inventory(files,owner)
    for _,file in ipairs(files) do
        local package=C.package(file)
        if package then
            local key=lower(package); owners[key]=owners[key] or {}; owners[key][owner]=true
        end
    end
end
for _,path in ipairs(AB_Paths) do
    local key=provider(path)
    if lower(path):sub(-4)=='.pak' or lower(path):sub(-5)=='.utoc' then
        local ok,err=pcall(function()
            if lower(path):sub(-5)=='.utoc' then
                assert(AB_Exists(path:sub(1,-6)..'.ucas'),'Missing .ucas')
                inventory(C.utoc(path),key)
            else
                local pak=C.pak(path)
                local entries={}
                for _,registry in ipairs(pak.registries) do
                    for _,e in ipairs(R.read(registry.data)) do entries[#entries+1]=e end
                end
                -- Commit ownership only after this container's metadata was read in full.
                inventory(pak.files,key)
                sources[#sources+1]={provider=key,path=path,entries=entries}
            end
        end)
        if not ok then failed[key]=true; log('Skipped automatic discovery for '..key..': '..tostring(err)..'; trying JSON fallback') end
    end
end
-- Inventory includes every indexed /Game package, including non-primary assets.
-- Registration conflict handling does not merge serialized property payloads.
local overlapping={}
for package,provided in pairs(owners) do
    local providers={}
    for owner in pairs(provided) do providers[#providers+1]=owner end
    if #providers>1 then
        table.sort(providers); overlapping[#overlapping+1]={package=package,providers=providers}
    end
end
table.sort(overlapping,function(a,b) return a.package<b.package end)
for _,overlap in ipairs(overlapping) do
    log('MERGE SKIPPED '..overlap.package..'; providers: '..table.concat(overlap.providers,', ')
        ..'; property-aware baseline merge not supported for this asset; normal engine replacement priority applies')
end
local candidates,known={},{}
local function validate(e)
    assert(type(e)=='table' and type(e.path)=='string' and type(e.id)=='string','Invalid asset record')
    assert(supported[e.type],'Unsupported primary type')
    local package,object=e.path:match('^(/Game/[%w_/%-]+)%.([%w_%-]+)$')
    assert(package and package:match('/([^/]+)$')==object and not package:find('//',1,true),'Noncanonical asset path: '..e.path)
    assert(e.id==e.type..':'..object,'Identity/path mismatch: '..e.id)
    return package,object
end
local function commit(pending,owner)
    assert(#pending<=4096,'Provider primary asset count exceeds 4096')
    local distinct={}
    for path in pairs(known[owner] or {}) do distinct[path]=true end
    for _,e in ipairs(pending) do distinct[lower(e.path)]=true end
    local count=0; for _ in pairs(distinct) do count=count+1 end
    assert(count<=4096,'Provider primary asset count exceeds 4096')
    -- Bad names/tags/bundles must not make the final shared registry fail.
    if #pending>0 then R.write(pending,24) end
    known[owner]=known[owner] or {}
    for _,e in ipairs(pending) do
        candidates[#candidates+1]=e; known[owner][lower(e.path)]=true
    end
    if #pending>0 then covered[owner]=true end
end
for _,source in ipairs(sources) do
    local count=0
    if not failed[source.provider] then
        local ok,err=pcall(function()
            local pending={}
            for _,e in ipairs(source.entries) do
                local provided=owners[lower(e.package)]
                -- A copied vanilla record is not evidence for a different addon.
                if provided and provided[source.provider] then
                    validate(e)
                    e.provider=source.provider; pending[#pending+1]=e
                end
            end
            commit(pending,source.provider); count=#pending
        end)
        if not ok then
            failed[source.provider]=true
            log('Skipped automatic discovery for '..source.provider..': '..tostring(err)..'; trying JSON fallback')
        end
    end
    log(source.path..': '..count..' owned primary records')
end
-- Registry metadata is preferred, but a registry need not list every package.
-- Inspect every IoStore provider and fill only records absent from its registry.
for _,path in ipairs(AB_Paths) do
    if lower(path):sub(-5)=='.utoc' then
        local owner=provider(path)
        local ok,result=pcall(function()
            local result=J.decode(AB_PackageRecords(path))
            assert(type(result)=='table' and type(result.records)=='table','Invalid package discovery response')
            local count=0
            for index in pairs(result.records) do
                assert(type(index)=='number' and index>=1 and index<=#result.records and index%1==0,'Expected dense package records')
                count=count+1
            end
            assert(count==#result.records,'Expected dense package records')
            return result
        end)
        if not ok then
            log('Skipped package header discovery '..path..': '..tostring(result)..'; other providers continue')
        else
            local pending,seen={},{}
            for _,e in ipairs(result.records or {}) do
                local valid,record=pcall(function()
                    validate(e)
                    local key=lower(e.path)
                    if not (known[owner] and known[owner][key]) and not seen[key] then
                        e.provider=owner
                        e.tags={{'PrimaryAssetType',{3,e.type}},{'PrimaryAssetName',{3,e.object}}}
                        e.bundles={}; e.chunks={}
                        return e
                    end
                end)
                if valid and record then
                    pending[#pending+1]=record; seen[lower(record.path)]=true
                elseif not valid then
                    log('Skipped package record in '..path..': '..tostring(record))
                end
            end
            local committed,err=pcall(commit,pending,owner)
            if committed then log('Package headers supplied '..#pending..' additional primary records: '..path)
            else log('Skipped package records for '..owner..': '..tostring(err)) end
        end
    end
end
for _,path in ipairs(AB_Paths) do
    if lower(path):sub(-14)=='.tlcaddon.json' then
        local ok,err=pcall(function()
            local data=AB_ReadFile(path,65536)
            local m=J.decode(data)
            assert(m.schema==1 and type(m.addon)=='string' and m.addon:match('^[%w_.-]+$'),'Invalid manifest')
            assert(type(m.container)=='string' and m.container:match('^[%w_-]+$'),'Invalid container basename')
            local owner=lower(assert(path:match('^(.*)/[^/]+$'))..'/'..m.container)
            for _,ext in ipairs({'.pak','.utoc','.ucas'}) do assert(AB_Exists(owner..ext),'Missing companion '..ext) end
            assert(type(m.assets)=='table' and #m.assets>0 and #m.assets<=256,'Invalid asset count')
            local pending={}
            for key in pairs(m.assets) do assert(type(key)=='number' and key>=1 and key<=#m.assets and key%1==0,'Expected dense asset array') end
            for _,e in ipairs(m.assets) do
                local package,object=validate(e)
                local cp,cn=supported[e.type]:match('^(.*)%.(.*)$')
                if not (known[owner] and known[owner][lower(e.path)]) then
                    pending[#pending+1]={type=e.type,id=e.id,path=e.path,package=package,object=object,
                        package_path=package:match('^(.*)/'),class_package=cp,class_name=cn,
                        class=supported[e.type],provider=owner,
                        tags={{'PrimaryAssetType',{3,e.type}},{'PrimaryAssetName',{3,object}}},bundles={},chunks={},flags=0}
                end
            end
            commit(pending,owner)
            log('JSON fallback supplied '..#pending..' records: '..path)
        end)
        if not ok then log('Rejected JSON fallback '..path..': '..tostring(err)) end
    end
end
-- Provider precedence is deterministic. Metadata conflicts never disable another
-- addon. The payload mount-order resolver must agree before claiming engine order.
for index,e in ipairs(candidates) do e.discovery_order=index end
table.sort(candidates,function(a,b)
    if a.provider~=b.provider then return a.provider<b.provider end
    return a.discovery_order<b.discovery_order
end)
local ids,paths={},{}
local function supersede(old,e)
    if not old then return end
    if ids[lower(old.id)]==old then ids[lower(old.id)]=nil end
    if paths[lower(old.path)]==old then paths[lower(old.path)]=nil end
    if old.provider~=e.provider then
        log('Primary metadata override '..e.id..': '..e.provider..' takes priority over '..old.provider)
    end
end
for _,e in ipairs(candidates) do
    local id,path=lower(e.id),lower(e.path)
    local old_id,old_path=ids[id],paths[path]
    supersede(old_id,e)
    if old_path~=old_id then supersede(old_path,e) end
    ids[id]=e; paths[path]=e
end
local selected,metadata,groups,providers={},{},{},{}
for _,e in pairs(ids) do
    if paths[lower(e.path)]==e then
        if not groups[e.provider] then groups[e.provider]={}; providers[#providers+1]=e.provider end
        local group=groups[e.provider]; group[#group+1]=e
    end
end
table.sort(providers)
for _,owner in ipairs(providers) do
    local group=groups[owner]
    if #selected+#group<=4096 then
        for _,e in ipairs(group) do
            selected[#selected+1]=e
            metadata[#metadata+1]={type=e.type,id=e.id,path=e.path,provider=e.provider}
        end
    else
        log('Skipped provider '..owner..': total primary asset limit 4096 would be exceeded')
    end
end
table.sort(selected,function(a,b) return a.id<b.id end)
table.sort(metadata,function(a,b) return a.id<b.id end)
if #selected==0 then return '',J.encode(metadata) end
selected[#selected+1]={package_path='/AssetBridgeRuntime',class_package='/Script/GameFeatures',class_name='GameFeatureData',
    package='/AssetBridgeRuntime/AssetBridgeRuntime',object='AssetBridgeRuntime',
    tags={{'PrimaryAssetType',{3,'GameFeatureData'}},{'PrimaryAssetName',{3,'AssetBridgeRuntime'}}},flags=0}
return R.write(selected,24),J.encode(metadata)
