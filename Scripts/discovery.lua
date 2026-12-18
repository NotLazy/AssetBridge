-- SPDX-License-Identifier: LicenseRef-AssetBridge-Restricted
local containers=require("containers")
local registry=require("registry")
local json=require("json")
local M={}
local cached
local function exists(path) local f=io.open(path,"rb"); if f then f:close(); return true end return false end
local function validate(records)
    assert(type(records)=="table" and #records<=65536,"Invalid discovered record list")
    local count=0
    for key in pairs(records) do
        assert(type(key)=="number" and key%1==0 and key>=1 and key<=#records,"Expected dense discovered record array")
        count=count+1
    end
    assert(count==#records,"Expected dense discovered record array")
    for _,entry in ipairs(records) do
        assert(type(entry)=="table" and (entry.type=="Item" or entry.type=="Skill"),"Unsupported discovered primary type")
        assert(type(entry.path)=="string","Missing discovered asset path")
        local package,name=entry.path:match("^(/Game/[%w_/%-]+)%.([%w_%-]+)$")
        assert(package and package:match("/([^/]+)$")==name and not package:find("//",1,true),
            "Expected canonical discovered asset path: "..entry.path)
        assert(entry.id==entry.type..":"..name,"Discovered identity/path mismatch: "..entry.path)
        assert(entry.package==nil or entry.package==package,"Discovered package/path mismatch: "..entry.path)
        entry.package=package
    end
end
function M.collect(log)
    if cached then return cached.entries,cached.covered,cached.candidates end
    if type(TLC_GetContainerPaths)~="function" then
        log("Container discovery unavailable; using JSON fallback")
        return {},{}
    end
    local available,paths=pcall(TLC_GetContainerPaths)
    if not available or type(paths)~="string" or paths:sub(1,6)=="ERROR:" then
        log("Container discovery unavailable; using JSON fallback: "..tostring(paths))
        return {},{}
    end
    local owners,registries,good,bad,recovered={},{},{},{},{}
    local function inventory(files,provider,pending)
        for _,path in ipairs(files) do
            local package=containers.package(path)
            if package then
                local key=package:lower(); pending[key]=true
            end
        end
    end
    local path_count=0
    for path in paths:gmatch("[^\r\n]+") do
        path_count=path_count+1
        local provider=path:sub(1,-6):lower()
        -- .pak has four characters; .utoc has five.
        if path:lower():sub(-4)==".pak" then provider=path:sub(1,-5):lower() end
        local ok,err=pcall(function()
            assert(path_count<=1024,"Container count exceeds 1024")
            local pending,source={},nil
            if path:lower():sub(-5)==".utoc" then
                assert(exists(path:sub(1,-6)..".ucas"),"Missing companion .ucas")
                inventory(containers.utoc(path),provider,pending)
            else
                local pak=containers.pak(path)
                inventory(pak.files,provider,pending)
                local records={}
                -- Publish this pak's discovery results only after all its registries parse.
                for _,binary in ipairs(pak.registries) do
                    for _,entry in ipairs(registry.read(binary.data)) do records[#records+1]=entry end
                    binary.data=nil
                end
                if #pak.registries>0 then
                    validate(records)
                    source={path=path,provider=provider,records=records,kind="registry"}
                end
            end
            -- Never let a corrupt parser's partial package inventory affect
            -- another mod's owner selection or suppress its fallback metadata.
            for key in pairs(pending) do owners[key]=owners[key] or {}; owners[key][provider]=true end
            if source then registries[#registries+1]=source; good[provider]=true end
        end)
        if not ok then bad[provider]=true; log("SKIPPED MOD automatic discovery "..path.."; JSON fallback remains available: "..tostring(err)) end
        if path:lower():sub(-5)==".utoc" and type(TLC_GetPackageRecords)=="function" then
            -- Header inspection is an independent source. In particular, a
            -- broken/missing registry must not prevent header-based recovery.
            local header_ok,header_error=pcall(function()
                local raw=TLC_GetPackageRecords(path)
                assert(type(raw)=="string","Package reader did not return JSON")
                local result=json.decode(raw)
                assert(type(result)=="table","Invalid package reader response")
                assert(not result.error,tostring(result.error))
                validate(result.records)
                for _,diagnostic in ipairs(result.diagnostics or {}) do
                    log("Package discovery skipped "..tostring(diagnostic.package).." from "..path..": "..tostring(diagnostic.reason))
                end
                if #result.records>0 then
                    for _,entry in ipairs(result.records) do
                        local key=entry.package:lower()
                        owners[key]=owners[key] or {}; owners[key][provider]=true
                    end
                    registries[#registries+1]={path=path,provider=provider,records=result.records,kind="header"}
                    recovered[provider]=true
                    log(string.format("Package headers %s: %d supported primary records",path,#result.records))
                end
            end)
            if not header_ok then log("Package discovery unavailable for "..path..": "..tostring(header_error)) end
        end
    end
    table.sort(registries,function(a,b)
        if a.provider~=b.provider then return a.provider<b.provider end
        if a.kind~=b.kind then return a.kind=="registry" end
        return a.path<b.path
    end)
    local chosen_owners={}
    for package,providers in pairs(owners) do
        local chosen,count,providers_list=nil,0,{}
        for provider in pairs(providers) do
            if not bad[provider] or recovered[provider] then
                count=count+1
                providers_list[#providers_list+1]=provider
                if not chosen or provider>chosen then chosen=provider end
            end
        end
        chosen_owners[package]=chosen
        if count>1 then
            table.sort(providers_list)
            log("MERGE SKIPPED "..package.." from ["..table.concat(providers_list,", ").."]: overlapping mod packages require a property schema; engine replacement priority still applies")
        end
    end
    local pending,covered,ids,object_paths,candidates={},{},{},{},{}
    local function replace(old,entry)
        if not old then return end
        old.superseded=true
        ids[old.entry.id:lower()],object_paths[old.entry.path:lower()]=nil,nil
        if old.entry.provider~=entry.provider then
            log("Registry declaration "..entry.id.." from "..entry.provider.." supersedes "..old.entry.provider.." (later provider order)")
        end
    end
    local known={}
    for _,source in ipairs(registries) do
        local selected=0
        if not bad[source.provider] or recovered[source.provider] then
            for _,entry in ipairs(source.records) do
                local provider=chosen_owners[entry.package:lower()]
                -- Copied vanilla/other-mod registry records are not declarations
                -- by this provider. Only accept packages in its own container set.
                local known_key=source.provider.."\0"..entry.path:lower()
                local package_owners=owners[entry.package:lower()]
                if package_owners and package_owners[source.provider] and (source.kind=="registry" or not known[known_key]) then
                    entry.provider=source.provider; entry.addon=source.path
                    candidates[#candidates+1]=entry
                    known[known_key]=true
                    if good[source.provider] then covered[source.provider]=true end
                    if provider==source.provider then
                    local id_key,path_key=entry.id:lower(),entry.path:lower()
                    local old_id,old_path=ids[id_key],object_paths[path_key]
                    replace(old_id,entry)
                    if old_path~=old_id then replace(old_path,entry) end
                    local record={entry=entry}
                    ids[id_key]=record; object_paths[path_key]=record; pending[#pending+1]=record
                    selected=selected+1
                    end
                end
            end
        end
        log(string.format("%s %s: %d supported primary records; %d backed by addon packages",source.kind=="header" and "Package headers" or "Registry",source.path,#source.records,selected))
    end
    local result={}
    for _,record in ipairs(pending) do if not record.superseded then result[#result+1]=record.entry end end
    -- The UE4SS frontend preflights all candidates before resolving priorities,
    -- retaining earlier healthy declarations when a later provider cannot load.
    cached={entries=result,covered=covered,candidates=candidates}
    return result,covered,candidates
end
return M
