-- Tests only manifest/lifecycle policy with a mocked engine. This is not runtime proof.
package.path = arg[1] .. "/Scripts/?.lua;" .. package.path
local json = require("json")
local real_print, real_open = print, io.open
local source = arg[1] .. "/Scripts/main.lua"
local hash = "747dc2553f7e68d8ea7ed0b2e0cac6d08943ea3f50dd6ed822e9293e0b45f58b"
local control_path = "/Game/Data/Assets/Modules/DA_Item_Module_ElectricGenerator.DA_Item_Module_ElectricGenerator"
local function entry(t, n) return {type=t, id=t .. ":" .. n, path="/Game/Mods/Test/" .. n .. "." .. n} end
local function manifest(id, entries) return {schema=1, addon=id, game_sha256=hash, container=id:gsub("%.","_"), assets=entries} end
local a, b = entry("Item", "ItemA"), entry("Skill", "SkillB")

local function scenario(name, config)
    package.loaded.discovery = config.discovery and {collect=function() return config.discovery,config.covered or {},config.candidates end} or nil
    local messages, file_messages, mutations, mutated_paths, requests, objects, registered = {}, {}, {}, {}, {}, {}, {}
    for _, id in ipairs(config.initially_registered or {}) do registered[id] = true end
    local files, paths, hook, loaded = {}, {}, nil, 0
    for i, m in ipairs(config.manifests or {manifest("test", {b, a})}) do
        local path = "X:/Paks/Addon" .. i .. "/test.tlcaddon.json"
        paths[#paths+1] = path
        files[path] = json.encode(m)
        if config.raw_manifest and i == (config.raw_manifest_index or 1) then files[path] = config.raw_manifest end
        if not config.missing_container and i ~= config.missing_container_index then
            for _, ext in ipairs({"pak", "utoc", "ucas"}) do files["X:/Paks/Addon"..i.."/"..m.container.."."..ext] = "binary" end
        end
        for _, e in ipairs(m.assets) do objects[e.path] = e end
    end
    for _,e in ipairs(config.discovery or {}) do objects[e.path]=e end
    for _,e in ipairs(config.candidates or {}) do objects[e.path]=e end
    objects[control_path] = {type="Item", id="control"}
    local addresses, next_address = {}, 1
    for path, e in pairs(objects) do
        local object = {path=path, entry=e, address=next_address}
        function object:IsValid() return true end
        function object:IsA(c) return not config.wrong_class and self.entry.id ~= config.wrong_class_id and self.path ~= config.wrong_class_path and c == "/Script/Voyage.Voyage" .. self.entry.type end
        function object:GetAddress() return self.address end
        function object:GetFullName() return "Voyage" .. self.entry.type .. " " .. self.path end
        objects[path], addresses[next_address] = object, object
        next_address = next_address + 1
    end
    local kismet = {}
    function kismet:IsValid() return true end
    function kismet:MakeSoftObjectPath(p) return p end
    function kismet:Conv_SoftObjPathToSoftObjRef(p) return p end
    function kismet:LoadAsset_Blocking(p)
        loaded=loaded+1
        if p == config.load_error_path then error("fixture load failure: " .. p) end
        return objects[p]
    end
    StaticFindObject = function(p)
        if p == "/Script/Engine.Default__KismetSystemLibrary" and not config.bad_kismet then return kismet end
        return nil
    end
    FName = function(t) return {GetComparisonIndex=function() return t == "Item" and 7 or 8 end} end
    TLC_GetManifestPaths = function() return table.concat(paths,"\n") .. "\n" end
    TLC_RegisterPrimaryAsset = function(address, t, allow)
        local object = assert(addresses[address]); local id = object.entry.id
        assert(t == (object.entry.type == "Item" and 7 or 8))
        requests[#requests+1] = {id=id, allow=allow}
        if config.native_unready then return "ERROR: native capability discovery has not succeeded" end
        if id == "control" then
            if config.control_error then error("fixture native control failure") end
            return config.control_result or (config.bad_control and "MISSING: control" or "EXISTING: control")
        end
        if id == config.conflict then return "CONFLICT: occupied" end
        if registered[id] then return "EXISTING: correct" end
        if not allow then return "MISSING: correct" end
        if id == config.registration_error then return "ERROR: fixture registration failure" end
        registered[id]=true; mutations[#mutations+1]=id; mutated_paths[#mutated_paths+1]=object.path
        return "REGISTERED: correct"
    end
    RegisterInitGameStatePreHook = function(f) hook=f end
    print = function(s) messages[#messages+1]=s end
    TLC_LogMessage = function(s) file_messages[#file_messages+1]=s end
    io.open = function(path, mode)
        local bytes=files[path]
        if not bytes then return nil end
        return {read=function() return bytes end,close=function() end}
    end
    dofile(source)
    assert(hook, "No early game-state hook")
    hook()
    if config.repeat_hook then
        if config.recover_control then config.bad_control = false end
        if config.recover_kismet then config.bad_kismet = false end
        hook()
        if config.recover_control or config.recover_kismet then hook() end
    end
    print, io.open = real_print, real_open
    assert(#mutations == (config.expected_mutations or 0), name .. ": unexpected mutations " .. #mutations)
    for _,request in ipairs(requests) do
        assert(request.id~="control" or request.allow==false,"Vanilla diagnostic must stay read-only")
        if config.native_unready then assert(request.allow==false,"Unready native capabilities must never permit registration") end
    end
    local log = table.concat(messages, "")
    assert(table.concat(file_messages, "\n") ~= "", name .. ": missing native file logging")
    for _, fragment in ipairs(config.expect_log or {}) do
        assert(log:find(fragment, 1, true), name .. ": missing diagnostic " .. fragment)
    end
    if config.no_native_calls then assert(#requests == 0 and loaded == 0, "Invalid manifests must fail before any native call or load") end
    if config.expect_skip then
        assert(log:find("SKIPPED MOD",1,true), name .. ": missing per-mod skip diagnostic")
        assert(table.concat(file_messages):find("SKIPPED MOD",1,true), name .. ": skip reason missing from file logger")
    end
    if config.expect_error then assert(log:find("Startup attempt failed:",1,true), name .. ": missing error")
    elseif config.expect_empty then assert(log:find("No discoverable",1,true), name .. ": missing empty-discovery result")
    else
        assert(log:find("Verified " .. tostring(config.expected_assets or 2) .. " assets",1,true), name .. ": missing success: " .. log)
        local expected_order = config.expected_order or {a.id, b.id}
        for i, id in ipairs(expected_order) do assert(mutations[i] == id, "Unexpected registration order") end
        for i,path in ipairs(config.expected_registered_paths or {}) do assert(mutated_paths[i]==path,"Wrong provider won after skipped mod: "..tostring(mutated_paths[i])) end
        assert(log:find(tostring(config.expected_mutations or 0) .. " newly registered",1,true), "Incorrect new-asset count")
        assert(loaded >= (config.expected_assets or 2)+1, "Must exercise direct path loading")
    end
    if config.repeat_hook then assert(log:find("0 newly registered",1,true), "Repeated startup is not idempotent") end
    real_print("PASS " .. name)
end

-- Exercise a real packaged manifest against either the current frontend or a
-- caller-supplied legacy Scripts directory, without touching a running game.
if arg[2] == "manifest" then
    local file = assert(real_open(arg[3], "rb"))
    local fixture = json.decode(file:read("*a")); file:close()
    local ordered = {}
    for _, e in ipairs(fixture.assets) do ordered[#ordered+1] = e end
    table.sort(ordered, function(x,y) if x.type ~= y.type then return x.type < y.type end return x.id < y.id end)
    local ids = {}; for _, e in ipairs(ordered) do ids[#ids+1] = e.id end
    scenario("packaged manifest registration and repeated startup", {
        manifests={fixture}, expected_assets=#ids, expected_mutations=#ids,
        expected_order=ids, repeat_hook=true})
    return
end

scenario("direct loading and idempotent registration", {expected_mutations=2,repeat_hook=true})
scenario("occupied runtime ID skips its own provider atomically", {
    conflict=b.id,expect_skip=true,expected_assets=0,expected_order={}})
scenario("wrong runtime class skips its provider", {
    wrong_class=true,expect_skip=true,expected_assets=0,expected_order={}})
scenario("missing companion container skips only its manifest", {
    missing_container=true,expect_skip=true,expect_empty=true,no_native_calls=true})
scenario("a replaced vanilla diagnostic remains read-only and does not stop healthy providers", {
    bad_control=true,expected_mutations=2,expect_log={"Vanilla control unavailable:","continuing isolated provider checks"}})
scenario("wrong primary identity on the vanilla diagnostic does not stop healthy providers", {
    control_result="ERROR: unexpected primary identity",expected_mutations=2,
    expect_log={"Vanilla control unavailable:","unexpected primary identity"}})
scenario("a vanilla diagnostic load exception does not stop healthy providers", {
    load_error_path=control_path,expected_mutations=2,
    expect_log={"Vanilla control unavailable:","fixture load failure"}})
scenario("a native vanilla diagnostic exception does not stop healthy providers", {
    control_error=true,expected_mutations=2,expect_log={"Vanilla control unavailable:","fixture native control failure"}})
scenario("unready native capabilities still block every provider before mutation", {
    native_unready=true,expected_assets=0,expected_order={},expect_skip=true,
    expect_log={"Vanilla control unavailable:","native capability discovery has not succeeded"}})
scenario("a transient global failure does not permanently disable later startup", {
    bad_kismet=true,recover_kismet=true,repeat_hook=true,expected_mutations=2,
    expect_log={"Startup attempt failed:","Verified 2 assets"}})
scenario("duplicate addon labels do not stop unrelated assets", {
    manifests={manifest("test",{a}),manifest("TEST",{b})},expected_mutations=2})
scenario("duplicate primary declarations select later provider", {
    manifests={manifest("one",{a}),manifest("two",{a})},expected_mutations=1,expected_assets=1,expected_order={a.id},
    expect_log={"supersedes", "addon1/one", "addon2/two"}})
local wrong=manifest("old",{b,a}); wrong.game_sha256=string.rep("a",64)
scenario("different authoring game hash is informational", {manifests={wrong},expected_mutations=2})
local no_hash=manifest("portable",{b,a}); no_hash.game_sha256=nil
scenario("manifest without authoring game hash is accepted", {manifests={no_hash},expected_mutations=2})
local malformed_hash=manifest("malformed",{a}); malformed_hash.game_sha256="wrong"
scenario("malformed provenance is isolated", {
    manifests={malformed_hash,manifest("healthy",{b})},expect_skip=true,expected_assets=1,expected_mutations=1,expected_order={b.id}})

local hyphen_item,hyphen_skill=entry("Item","DA_Item-With-Hyphens"),entry("Skill","DA_Skill-With-Hyphens")
hyphen_item.path="/Game/Mods/Hyphen-Folder/DA_Item-With-Hyphens.DA_Item-With-Hyphens"
scenario("hyphens in package folders and object names register normally", {
    manifests={manifest("hyphen-addon",{hyphen_skill,hyphen_item})},expected_mutations=2,
    expected_order={hyphen_item.id,hyphen_skill.id},repeat_hook=true})
local invalid_path=entry("Item","Invalid"); invalid_path.path="/Game/Mods//Invalid.Invalid"
scenario("invalid second declaration cannot publish its valid prefix", {
    manifests={manifest("broken",{a,invalid_path}),manifest("healthy",{b})},expected_assets=1,
    expected_mutations=1,expected_order={b.id},expect_skip=true,expect_log={"Empty package path segment"}})
scenario("malformed JSON between good mods does not stop discovery", {
    manifests={manifest("healthy-before",{a}),manifest("broken",{invalid_path}),manifest("healthy-after",{b})},
    raw_manifest="this is not JSON",raw_manifest_index=2,expected_mutations=2,expect_skip=true})
scenario("failed preflight cannot register a valid prefix of its mod", {
    manifests={manifest("broken",{a,b}),manifest("healthy-after",{hyphen_item})},conflict=b.id,
    expected_assets=1,expected_mutations=1,expected_order={hyphen_item.id},expect_skip=true,repeat_hook=true})
scenario("load exception skips only its provider", {
    manifests={manifest("broken",{a}),manifest("healthy-after",{b})},load_error_path=a.path,
    expected_assets=1,expected_mutations=1,expected_order={b.id},expect_skip=true})
scenario("registration failure continues other providers", {
    manifests={manifest("broken",{a}),manifest("healthy-after",{b})},registration_error=a.id,
    expected_assets=1,expected_mutations=1,expected_order={b.id},expect_skip=true})
local shared_old,shared_new=entry("Item","Shared"),entry("Item","Shared")
shared_old.path="/Game/Mods/Earlier/Shared.Shared"
shared_new.path="/Game/Mods/Later/Shared.Shared"
scenario("a later wrong-class provider cannot hide an earlier healthy primary ID", {
    manifests={manifest("earlier-healthy",{shared_old}),manifest("later-broken",{shared_new})},
    wrong_class_path=shared_new.path,expected_assets=1,expected_mutations=1,expected_order={shared_old.id},
    expected_registered_paths={shared_old.path},expect_skip=true})
scenario("a later unloadable provider cannot hide an earlier healthy primary ID", {
    manifests={manifest("earlier-healthy",{shared_old}),manifest("later-broken",{shared_new})},
    load_error_path=shared_new.path,expected_assets=1,expected_mutations=1,expected_order={shared_old.id},
    expected_registered_paths={shared_old.path},expect_skip=true})
local malformed = '{"schema":1,"addon":"badarray","container":"badarray","game_sha256":"' .. hash .. '","assets":{"1":' .. json.encode(a) .. '}}'
scenario("object-shaped asset array is skipped", {
    raw_manifest=malformed,manifests={manifest("badarray",{a})},expect_empty=true,expect_skip=true,no_native_calls=true,
    expect_log={"Invalid asset list"}})
local forbidden=entry("Item","Bad"); forbidden.path="/Game/Mods/../Bad.Bad"
scenario("hyphen support does not allow traversal", {
    manifests={manifest("badpath",{forbidden}),manifest("healthy",{b})},expect_skip=true,
    expected_assets=1,expected_mutations=1,expected_order={b.id}})

if arg[2] == "optional" then
    scenario("fallback registry supplies item; bridge adds skill", {
        initially_registered={a.id}, expected_mutations=1, expected_order={b.id}, repeat_hook=true})
    scenario("fallback registry supplies skill; bridge adds item", {
        initially_registered={b.id}, expected_mutations=1, expected_order={a.id}, repeat_hook=true})
    scenario("fallback registry supplies all entries; bridge verifies without mutations", {
        initially_registered={a.id,b.id}, expected_mutations=0, expected_order={}, repeat_hook=true})
end

if arg[2] == "discovery" then
    local function auto(e,provider)
        return {type=e.type,id=e.id,path=e.path,addon="Registry: "..provider,provider=provider}
    end
    local provider="x:/paks/addon1/test"
    scenario("registry-only startup without JSON and repeated hook", {
        manifests={},discovery={auto(b,provider),auto(a,provider)},expected_mutations=2,repeat_hook=true})
    scenario("invalid sidecar does not invalidate successful automatic discovery", {
        raw_manifest="this is not JSON",discovery={auto(b,provider),auto(a,provider)},covered={[provider]=true},expected_mutations=2,expect_skip=true})
    scenario("JSON fallback and registry declarations combine", {
        manifests={manifest("fallback",{b})},discovery={auto(a,"x:/paks/automatic")},expected_mutations=2})
    scenario("same provider registry plus optional JSON deduplicates", {
        discovery={auto(a,provider),auto(b,provider)},expected_mutations=2})
    scenario("JSON supplements paths missing from a partially covered registry", {
        discovery={auto(a,provider)},covered={[provider]=true},expected_mutations=2})
    scenario("registry and fallback conflicting metadata select later provider", {
        discovery={auto(a,"x:/paks/other")},expected_mutations=2,expect_log={"supersedes"}})
    scenario("automatic path/name mismatch skips only its provider", {
        manifests={manifest("healthy",{b})},discovery={{type="Item",id="Item:Wrong",path=a.path,addon="Registry",provider=provider}},
        expect_skip=true,expected_assets=1,expected_mutations=1,expected_order={b.id}})
    scenario("automatic bad runtime class does not block a healthy provider", {
        manifests={},discovery={auto(a,provider),auto(b,"x:/paks/healthy")},wrong_class_id=a.id,
        expect_skip=true,expected_assets=1,expected_mutations=1,expected_order={b.id}})
    scenario("automatic occupied ID skips its provider before mutation", {
        manifests={},discovery={auto(a,provider),auto(b,provider)},conflict=b.id,expect_skip=true,expected_assets=0,expected_order={}})
    scenario("registry hyphen names register without JSON", {
        manifests={},discovery={auto(hyphen_item,provider),auto(hyphen_skill,provider)},expected_mutations=2,
        expected_order={hyphen_item.id,hyphen_skill.id}})
    scenario("retained registry candidates restore earlier healthy providers after later preflight failure", {
        manifests={},discovery={auto(shared_new,"x:/paks/z-broken")},
        candidates={auto(shared_old,"x:/paks/a-healthy"),auto(shared_new,"x:/paks/z-broken")},
        wrong_class_path=shared_new.path,expected_assets=1,expected_mutations=1,expected_order={shared_old.id},
        expected_registered_paths={shared_old.path},expect_skip=true})
end
real_print("Frontend policy regressions passed; game calls are mocked.")
