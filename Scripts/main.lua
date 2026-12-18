-- SPDX-License-Identifier: LicenseRef-AssetBridge-Restricted
-- Addon metadata is data, never evaluated as Lua. Registration runs on the game
-- thread before InitGameState; skill purchases use the game's normal systems.
local json = require("json")
local discovery = require("discovery")
local prefix = "[TLCAddonRegistrar] "
local busy = false
local supported = {Item = "/Script/Voyage.VoyageItem", Skill = "/Script/Voyage.VoyageSkill"}

local function log(message)
    message = prefix .. tostring(message)
    print(message .. "\n")
    -- UE4SS also prints to its own log. Keep skip reasons beside the native
    -- registrar even if its console/file logging is disabled by the user.
    if type(TLC_LogMessage) == "function" then pcall(TLC_LogMessage, message) end
end
local function validate_entry(entry)
    assert(type(entry) == "table" and supported[entry.type], "Unsupported primary type")
    assert(type(entry.path) == "string", "Missing asset path")
    local package, name = entry.path:match("^(/Game/[%w_/%-]+)%.([%w_%-]+)$")
    assert(package and package:match("/([^/]+)$") == name, "Expected a top-level canonical object path: " .. entry.path)
    assert(not package:find("//", 1, true), "Empty package path segment: " .. entry.path)
    assert(entry.id == entry.type .. ":" .. name, "Registry/manifest identity/path mismatch: " .. entry.path)
end
local function read_file(path)
    local file = assert(io.open(path, "rb"), "Cannot read " .. path)
    local bytes = file:read(65537)
    file:close()
    assert(bytes and #bytes <= 65536, "Manifest exceeds 64 KiB: " .. path)
    return bytes
end

local function manifests(automatic)
    if type(TLC_GetManifestPaths) ~= "function" then
        log("Manifest discovery unavailable: native bridge did not load")
        return {}
    end
    local ok, paths = pcall(TLC_GetManifestPaths)
    if not ok or type(paths) ~= "string" or paths:sub(1, 6) == "ERROR:" then
        log("Manifest discovery unavailable: " .. tostring(paths))
        return {}
    end
    local result, known = {}, {}
    for _, entry in ipairs(automatic) do
        if type(entry.provider) == "string" and type(entry.path) == "string" then
            known[entry.provider:lower() .. "\0" .. entry.path:lower()] = true
        end
    end
    local function append_manifest(path)
        local manifest = json.decode(read_file(path))
        local directory = assert(path:match("^(.*)/[^/]+$"))
        local provider_key = type(manifest.container)=="string" and (directory.."/"..manifest.container):lower()
        assert(manifest.schema == 1, "Unsupported manifest schema: " .. path)
        assert(type(manifest.addon) == "string" and manifest.addon:match("^[%w_.-]+$"), "Invalid addon ID")
        local provider = manifest.addon .. " [" .. path .. "]"
        -- Optional authoring provenance, not a compatibility gate. Native code
        -- checks actual engine capabilities and every loaded asset is preflighted.
        if manifest.game_sha256 ~= nil then
            assert(type(manifest.game_sha256) == "string" and #manifest.game_sha256 == 64
                   and manifest.game_sha256:match("^%x+$"), "Malformed informational game_sha256")
        end
        assert(type(manifest.container) == "string" and manifest.container:match("^[%w_-]+$"), "Invalid container basename")
        for _, extension in ipairs({"pak", "utoc", "ucas"}) do
            local file = assert(io.open(directory .. "/" .. manifest.container .. "." .. extension, "rb"),
                                "Missing container for " .. manifest.addon .. ": " .. extension)
            file:close()
        end
        assert(type(manifest.assets) == "table" and #manifest.assets > 0 and #manifest.assets <= 256, "Invalid asset list")
        local asset_count = 0
        for key in pairs(manifest.assets) do
            assert(type(key) == "number" and key % 1 == 0 and key >= 1 and key <= #manifest.assets,
                   "Expected a dense asset array: " .. provider)
            asset_count = asset_count + 1
        end
        assert(asset_count == #manifest.assets, "Expected a dense asset array: " .. provider)
        local pending, ids, object_paths = {}, {}, {}
        for _, entry in ipairs(manifest.assets) do
            validate_entry(entry)
            local id_key = entry.id:lower()
            assert(not ids[id_key], "Duplicate primary ID declaration within " .. provider .. ": " .. entry.id)
            ids[id_key] = provider .. " -> " .. entry.path
            local path_key = entry.path:lower()
            assert(not object_paths[path_key], "Duplicate primary object path within " .. provider .. ": " .. entry.path)
            object_paths[path_key] = provider .. " -> " .. entry.id
            entry.addon = manifest.addon
            entry.provider = provider_key
            entry.source = path
            pending[#pending + 1] = entry
        end
        -- A malformed later declaration cannot publish a valid prefix of a mod.
        for _, entry in ipairs(pending) do
            local key = provider_key .. "\0" .. entry.path:lower()
            if not known[key] then result[#result + 1] = entry; known[key] = true end
        end
    end
    for path in paths:gmatch("[^\r\n]+") do
        local success, err = pcall(append_manifest, path)
        if not success then log("SKIPPED MOD " .. path .. ": " .. tostring(err)) end
    end
    -- Register items before skills that reference them, independent of manifest order.
    table.sort(result, function(a, b)
        if a.type ~= b.type then return a.type < b.type end
        return a.id < b.id
    end)
    return result
end

local function load_by_path(kismet, path)
    local object = StaticFindObject(path)
    if object and object:IsValid() then return object end
    -- UE4SS LoadAsset first queries the registry and cannot load our missing entry.
    local soft_path = kismet:MakeSoftObjectPath(path)
    local reference = kismet:Conv_SoftObjPathToSoftObjRef(soft_path)
    return kismet:LoadAsset_Blocking(reference)
end

local function run()
    local automatic, covered = {}, {}
    local discovered, found, coverage, candidates = pcall(discovery.collect, log)
    if discovered then automatic, covered = candidates or found, coverage
    else log("Automatic discovery unavailable; using JSON fallback: " .. tostring(found)) end
    local groups, by_provider = {}, {}
    local function collect(entry)
        local provider = type(entry) == "table" and entry.provider
        if type(provider) ~= "string" then provider = type(entry) == "table" and (entry.source or entry.addon) or "unknown source" end
        provider = tostring(provider):lower()
        local group = by_provider[provider]
        if not group then
            group = {provider = provider, entries = {}, addon = type(entry) == "table" and entry.addon or provider}
            by_provider[provider], groups[#groups + 1] = group, group
        end
        group.entries[#group.entries + 1] = entry
    end
    for _, entry in ipairs(automatic) do collect(entry) end
    for _, entry in ipairs(manifests(automatic)) do collect(entry) end
    table.sort(groups, function(a, b) return a.provider < b.provider end)
    local entries = {}
    for _, group in ipairs(groups) do
        local success, err = pcall(function()
            assert(#group.entries <= 4096, "Mod primary asset count exceeds 4096")
            local own_ids, own_paths = {}, {}
            for _, entry in ipairs(group.entries) do
                validate_entry(entry)
                local id, path = entry.id:lower(), entry.path:lower()
                local old = own_ids[id] or own_paths[path]
                assert(not old or (old.id:lower() == id and old.path:lower() == path),
                    "Conflicting primary declarations within mod: " .. entry.id)
                own_ids[id], own_paths[path] = entry, entry
            end
        end)
        if not success then log("SKIPPED MOD " .. tostring(group.addon) .. " [" .. group.provider .. "]: " .. tostring(err))
        else
            for _, entry in ipairs(group.entries) do
                entries[#entries + 1] = {entry = entry, group = group}
            end
        end
    end
    table.sort(entries,function(a,b) if a.entry.type~=b.entry.type then return a.entry.type<b.entry.type end return a.entry.id<b.entry.id end)
    if #entries == 0 then log("No discoverable addon primary assets or fallback manifests found") return end
    local kismet = StaticFindObject("/Script/Engine.Default__KismetSystemLibrary")
    assert(kismet and kismet:IsValid(), "KismetSystemLibrary unavailable")
    assert(type(TLC_RegisterPrimaryAsset) == "function", "Native registrar unavailable")

    -- Mods can replace this vanilla asset too, so it is a read-only diagnostic.
    -- Every provider still must pass the native capability/identity/class checks.
    local control_ok, control_error = pcall(function()
        local control_path = "/Game/Data/Assets/Modules/DA_Item_Module_ElectricGenerator.DA_Item_Module_ElectricGenerator"
        local control = load_by_path(kismet, control_path)
        assert(control and control:IsValid(), "Cannot load vanilla diagnostic asset: " .. control_path)
        local result = TLC_RegisterPrimaryAsset(control:GetAddress(), FName("Item"):GetComparisonIndex(), false)
        log("Vanilla control: " .. tostring(result))
        assert(type(result) == "string" and result:sub(1, 9) == "EXISTING:", "Vanilla diagnostic failed: " .. tostring(result))
    end)
    if not control_ok then
        log("Vanilla control unavailable: " .. tostring(control_error) .. "; continuing isolated provider checks")
    end

    local loaded = {}
    for _, record in ipairs(entries) do
        local entry, group = record.entry, record.group
        if not group.failed then
            local success, object = pcall(function()
                local asset = load_by_path(kismet, entry.path)
                assert(asset and asset:IsValid(), "Cannot load addon asset: " .. entry.path)
                assert(asset:IsA(supported[entry.type]), "Unexpected class: " .. entry.path)
                local actual_path = asset:GetFullName():match(" (%S+)$")
                assert(actual_path and actual_path:lower() == entry.path:lower(), "Loaded object path differs: " .. entry.path)
                local check = TLC_RegisterPrimaryAsset(asset:GetAddress(), FName(entry.type):GetComparisonIndex(), false)
                log(entry.id .. " preflight => " .. check)
                assert(check:sub(1, 8) == "MISSING:" or check:sub(1, 9) == "EXISTING:", check)
                return asset
            end)
            if success then loaded[#loaded + 1] = {entry = entry, object = object, group = group}
            else
                group.failed = true
                log("SKIPPED MOD " .. tostring(group.addon) .. " [" .. group.provider .. "]: " .. tostring(object))
            end
        end
    end
    -- Commit priority only after a provider's complete preflight succeeds. An
    -- unloadable later provider must not hide a healthy earlier declaration.
    table.sort(loaded,function(a,b) return a.group.provider<b.group.provider end)
    local selected,ids,paths={},{},{}
    local function replace(previous, record)
        if not previous then return end
        previous.superseded=true
        ids[previous.entry.id:lower()],paths[previous.entry.path:lower()]=nil,nil
        if previous.group.provider~=record.group.provider then
            log("Compatibility declaration "..record.entry.id.." from "..record.group.provider..
                " supersedes "..previous.group.provider.." (later provider order)")
        end
    end
    for _,record in ipairs(loaded) do
        if not record.group.failed then
            local entry=record.entry
            local previous_id,previous_path=ids[entry.id:lower()],paths[entry.path:lower()]
            replace(previous_id,record)
            if previous_path~=previous_id then replace(previous_path,record) end
            ids[entry.id:lower()],paths[entry.path:lower()]=record,record
            selected[#selected+1]=record
        end
    end
    loaded={}
    for _,record in ipairs(selected) do if not record.superseded then loaded[#loaded+1]=record end end
    table.sort(loaded,function(a,b) if a.entry.type~=b.entry.type then return a.entry.type<b.entry.type end return a.entry.id<b.entry.id end)
    local new_count, verified_count = 0, 0
    for _, record in ipairs(loaded) do
        local entry, object, group = record.entry, record.object, record.group
        if not group.failed then
            local success, result = pcall(function()
                log("Registering " .. entry.id .. " from " .. entry.addon)
                local registered = TLC_RegisterPrimaryAsset(object:GetAddress(), FName(entry.type):GetComparisonIndex(), true)
                log(entry.id .. " => " .. registered)
                assert(registered:sub(1, 11) == "REGISTERED:" or registered:sub(1, 9) == "EXISTING:", registered)
                return registered
            end)
            if success then
                verified_count = verified_count + 1
                if result:sub(1, 11) == "REGISTERED:" then new_count = new_count + 1 end
            else
                group.failed = true
                log("SKIPPED MOD remaining assets " .. tostring(group.addon) .. " [" .. group.provider .. "]: " .. tostring(result))
            end
        end
    end
    log(string.format("Verified %d assets; %d newly registered. Recipes use native skill unlocks.", verified_count, new_count))
end

RegisterInitGameStatePreHook(function()
    if busy then return end
    busy = true
    local ok, err = pcall(run)
    busy = false
    if not ok then
        log("Startup attempt failed: " .. tostring(err) .. "; a later InitGameState may retry")
    end
end)
log("AssetBridge 0.3.1 startup hook installed; waiting for InitGameState")
