// SPDX-License-Identifier: LicenseRef-AssetBridge-Restricted
// Capability-discovered bridge. Uses engine constructors and registration;
// never edits the manager's maps or changes the existing Item type flags.
#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#include <bcrypt.h>
#include <array>
#include <algorithm>
#include <cstddef>
#include <cstdint>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <iomanip>
#include <memory>
#include <sstream>
#include <stdexcept>
#include "capability_resolver.hpp"
#include "binary_helpers.hpp"
#pragma warning(push)
#pragma warning(disable: 4100) // Unused parameters in the upstream virtual no-op methods.
#include <Mod/CppUserModBase.hpp>
#include <LuaMadeSimple/LuaMadeSimple.hpp>
#pragma warning(pop)

extern "C" char* assetbridge_read_packages(const char* path);
extern "C" void assetbridge_free_package_json(char* value);

namespace {
using RC::LuaMadeSimple::Lua;
tlc::Symbols symbols{};
bool ready{};
bool (*is_game_thread)(){};

std::filesystem::path module_path(HMODULE module) {
    std::wstring path(32768, L'\0');
    auto length = GetModuleFileNameW(module, path.data(), static_cast<DWORD>(path.size()));
    if (!length || length >= path.size()) throw std::runtime_error("Cannot identify module path");
    path.resize(length);
    return path;
}

void log(const std::string& message) {
    HMODULE self{};
    GetModuleHandleExW(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT,
                      reinterpret_cast<LPCWSTR>(&log), &self);
    std::ofstream stream(module_path(self).parent_path() / "registrar.log", std::ios::app);
    stream << GetTickCount64() << " " << message << std::endl;
}

std::string sha256(const std::filesystem::path& path) {
    std::ifstream stream(path, std::ios::binary);
    if (!stream) throw std::runtime_error("Cannot read module for build validation");
    BCRYPT_ALG_HANDLE algorithm{};
    BCRYPT_HASH_HANDLE hash{};
    if (BCryptOpenAlgorithmProvider(&algorithm, BCRYPT_SHA256_ALGORITHM, nullptr, 0) < 0)
        throw std::runtime_error("Cannot initialize SHA-256");
    auto status = BCryptCreateHash(algorithm, &hash, nullptr, 0, nullptr, 0, 0);
    std::array<unsigned char, 65536> buffer{};
    while (status >= 0 && stream) {
        stream.read(reinterpret_cast<char*>(buffer.data()), buffer.size());
        if (stream.gcount()) status = BCryptHashData(hash, buffer.data(), static_cast<ULONG>(stream.gcount()), 0);
    }
    std::array<unsigned char, 32> digest{};
    if (status >= 0 && !stream.bad()) status = BCryptFinishHash(hash, digest.data(), static_cast<ULONG>(digest.size()), 0);
    else status = -1;
    if (hash) BCryptDestroyHash(hash);
    BCryptCloseAlgorithmProvider(algorithm, 0);
    if (status < 0) throw std::runtime_error("Module hash failed");
    std::ostringstream result;
    for (auto byte : digest) result << std::hex << std::setw(2) << std::setfill('0') << unsigned(byte);
    return result.str();
}

uintptr_t address(tlc::Symbol symbol) { return tlc::address(symbols,symbol); }
template<class T> T function(tlc::Symbol symbol) { return reinterpret_cast<T>(address(symbol)); }
template<class T> T read(const void* object, size_t offset) {
    T value;
    std::memcpy(&value, static_cast<const std::byte*>(object) + offset, sizeof value);
    return value;
}

bool readable(const void* pointer, size_t size) {
    if (!pointer || !size) return false;
    MEMORY_BASIC_INFORMATION region{};
    if (!VirtualQuery(pointer, &region, sizeof region) || region.State != MEM_COMMIT ||
        (region.Protect & (PAGE_NOACCESS | PAGE_GUARD))) return false;
    auto begin = reinterpret_cast<uintptr_t>(pointer);
    auto end = reinterpret_cast<uintptr_t>(region.BaseAddress) + region.RegionSize;
    return begin <= end && size <= end - begin;
}

struct PrimaryId { uint64_t type{}, name{}; };
static_assert(sizeof(PrimaryId) == 16);

// This opaque layout is established by CreateAssetData's reflected exec wrapper.
// Engine code constructs and destroys all owning fields; C++ never frees them.
struct AssetData {
    alignas(8) std::array<std::byte, 0x50> value{};
    uint64_t canary = 0x61fb6c578d11a070ull;
    bool constructed{};
    explicit AssetData(void* object) {
        function<void*(*)(void*, void*, uint32_t)>(tlc::Symbol::create_data)(value.data(), object, 0);
        constructed = true;
        if (canary != 0x61fb6c578d11a070ull) std::terminate();
    }
    ~AssetData() {
        if (!constructed) return;
        function<void(*)(void*)>(tlc::Symbol::release_shared)(read<void*>(value.data(), 0x48));
        function<void(*)(void*)>(tlc::Symbol::release_tags)(value.data() + 0x38);
    }
    AssetData(const AssetData&) = delete;
};

struct SoftPath {
    alignas(8) std::array<std::byte, 0x20> value{};
    ~SoftPath() {
        if (auto allocated = read<void*>(value.data(), 0x10))
            function<void(*)(void*)>(tlc::Symbol::free_memory)(allocated);
    }
    SoftPath() = default;
    SoftPath(const SoftPath&) = delete;
};

std::string register_item(void* object, uint32_t expected_type, bool allow_registration) {
    if (!ready) return "ERROR: native capability discovery has not succeeded; see registrar.log";
    if (!is_game_thread || !is_game_thread()) return "ERROR: registration requires the game thread";
    if (!readable(object, 0x28)) return "ERROR: invalid object address";
    auto object_table = read<void*>(object, 0);
    if (!readable(object_table, 0x1c0)) return "ERROR: invalid object vtable";
    auto is_asset = read<bool(*)(void*)>(object_table, 0x1b0);
    if (!is_asset(object)) return "ERROR: object is not an asset";
    PrimaryId id{};
    read<PrimaryId*(*)(void*, PrimaryId*)>(object_table, 0x1b8)(object, &id);
    if (!id.type || !id.name || id.type != uint64_t(expected_type) ||
        id.name != read<uint64_t>(object, 0x18)) return "ERROR: unexpected primary identity";

    // Guard the accessor before calling it: its error path is not a harmless null return.
    auto engine = *reinterpret_cast<void**>(address(tlc::Symbol::engine_global));
    if (!readable(engine, 0x3a8)) return "RETRY: engine not ready";
    auto manager = read<void*>(engine, 0x3a0);
    if (!readable(manager, 8) || read<uintptr_t>(manager, 0) != address(tlc::Symbol::manager_table))
        return "RETRY: VoyageAssetManager not ready";
    auto manager_table = read<void*>(manager, 0);
    if (!readable(manager_table, 0x4d8) ||
        read<uintptr_t>(manager_table, 0x320) != address(tlc::Symbol::get_primary_path) ||
        read<uintptr_t>(manager_table, 0x350) != address(tlc::Symbol::enumerate_primary) ||
        read<uintptr_t>(manager_table, 0x4d0) != address(tlc::Symbol::register_primary))
        return "ERROR: manager virtual methods differ from discovered capabilities";

    log("Constructing FAssetData");
    AssetData data(object);
    const auto package = read<uint64_t>(data.value.data(), 0);
    const auto name = read<uint64_t>(data.value.data(), 0x10);
    if (!package || name != id.name) return "ERROR: engine returned inconsistent asset metadata";
    SoftPath before;
    read<void*(*)(void*, void*, const PrimaryId*)>(manager_table, 0x320)(manager, before.value.data(), &id);
    const auto previous_package = read<uint64_t>(before.value.data(), 0);
    const auto previous_name = read<uint64_t>(before.value.data(), 8);
    const bool existed = previous_package != 0 || previous_name != 0;
    if (existed && (previous_package != package || previous_name != name ||
                    read<int32_t>(before.value.data(), 0x18) > 1))
        return "CONFLICT: primary ID already maps to a different path";
    if (!existed) {
        if (!allow_registration) return "MISSING: validated asset needs primary registration";
        log("Primary ID missing; calling discovered RegisterSpecificPrimaryAsset");
        if (!read<bool(*)(void*, const PrimaryId*, const void*)>(manager_table, 0x4d0)(manager, &id, data.value.data()))
            return "ERROR: RegisterSpecificPrimaryAsset returned false";
    }
    log("Resolving exact primary ID through the game's task resolver");
    auto resolved = function<void*(*)(void*, const PrimaryId*)>(tlc::Symbol::resolve_primary)(manager, &id);
    if (resolved != object) return "ERROR: post-registration primary ID did not resolve to the supplied object";
    // GetAllSkills uses this same primary-ID enumeration slot before loading skills.
    struct IdArray { PrimaryId* data{}; int32_t size{}, capacity{}; } ids;
    read<bool(*)(void*, uint64_t, void*, uint32_t)>(manager_table, 0x350)(manager, id.type, &ids, 0);
    bool found = false;
    if (ids.size >= 0 && ids.size <= ids.capacity && ids.size <= 1000000)
        for (int32_t i = 0; i < ids.size; ++i)
            if (ids.data[i].type == id.type && ids.data[i].name == id.name) found = true;
    if (ids.data) function<void(*)(void*)>(tlc::Symbol::free_memory)(ids.data);
    if (!found) return "ERROR: registered ID is absent from primary-type enumeration";
    return existed ? "EXISTING: exact ID/path/object verified" : "REGISTERED: previously missing ID now resolves to exact object";
}

int discover(const Lua& lua) {
    try {
        if (!ready) throw std::runtime_error("Registrar native bridge is not ready");
        const auto paks = module_path(nullptr).parent_path().parent_path().parent_path() / "Content/Paks";
        std::vector<std::string> paths;
        auto flags = std::filesystem::directory_options::skip_permission_denied;
        for (auto it = std::filesystem::recursive_directory_iterator(paks, flags);
             it != std::filesystem::recursive_directory_iterator(); ++it) {
            try {
            const auto attributes = GetFileAttributesW(it->path().c_str());
            if (attributes == INVALID_FILE_ATTRIBUTES || attributes & FILE_ATTRIBUTE_REPARSE_POINT) {
                it.disable_recursion_pending();
                log("SKIPPED MOD inaccessible or linked path: " + it->path().string());
                continue;
            }
            if (it.depth() >= 32 && it->is_directory()) {
                it.disable_recursion_pending();
                log("SKIPPED MOD folder nesting exceeds 32: " + it->path().string());
                continue;
            }
            if (!it->is_regular_file() || it->is_symlink()) continue;
            auto name = it->path().filename().string();
            std::transform(name.begin(), name.end(), name.begin(), [](unsigned char c) { return static_cast<char>(std::tolower(c)); });
            if (!name.ends_with(".tlcaddon.json")) continue;
            if (it->file_size() > 65536) {
                log("SKIPPED MOD manifest exceeds 64 KiB: " + it->path().string());
                continue;
            }
            if (paths.size() >= 1024) {
                log("SKIPPED MOD manifest count exceeds 1024: " + it->path().string());
                continue;
            }
            auto utf8 = it->path().generic_u8string();
            std::string path(reinterpret_cast<const char*>(utf8.data()), utf8.size());
            if (path.find_first_of("\r\n") != std::string::npos) {
                log("SKIPPED MOD manifest path contains a newline");
                continue;
            }
            paths.push_back(std::move(path));
            } catch (const std::exception& error) {
                log(std::string("SKIPPED MOD manifest inventory entry: ") + error.what());
            }
        }
        std::sort(paths.begin(), paths.end());
        std::string result;
        for (const auto& path : paths) { result += path; result += '\n'; }
        lua.set_string(std::string_view(result));
    } catch (const std::exception& error) {
        log(error.what());
        lua.set_string(std::string_view(std::string("ERROR: ") + error.what()));
    }
    return 1;
}

int bridge(const Lua& lua) {
    std::string result;
    try {
        if (!lua.is_integer(1) || !lua.is_integer(2) || !lua.is_bool(3))
            throw std::runtime_error("Expected object address, primary-type comparison index, and registration flag");
        auto address = lua.get_integer(1);
        // LuaMadeSimple getters consume their stack entry.
        auto type = lua.get_integer(1);
        if (address <= 0 || type <= 0 || type > UINT32_MAX) throw std::runtime_error("Invalid bridge arguments");
        auto allow_registration = lua.get_bool(1);
        result = register_item(reinterpret_cast<void*>(address), static_cast<uint32_t>(type), allow_registration);
    } catch (const std::exception& error) { result = std::string("ERROR: ") + error.what(); }
    log(result);
    lua.set_string(std::string_view(result));
    return 1;
}

int discover_containers(const Lua& lua) {
    try {
        if (!ready) throw std::runtime_error("Registrar native bridge is not ready");
        const auto root=module_path(nullptr).parent_path().parent_path().parent_path()/"Content/Paks";
        std::vector<std::string> paths;
        for (auto it=std::filesystem::recursive_directory_iterator(root,std::filesystem::directory_options::skip_permission_denied);
             it!=std::filesystem::recursive_directory_iterator(); ++it) {
            try {
            const auto attributes=GetFileAttributesW(it->path().c_str());
            if (attributes==INVALID_FILE_ATTRIBUTES || attributes & FILE_ATTRIBUTE_REPARSE_POINT) {
                it.disable_recursion_pending();
                log("SKIPPED MOD inaccessible or linked path: "+it->path().string());
                continue;
            }
            if (it.depth()>=32 && it->is_directory()) {
                it.disable_recursion_pending();
                log("SKIPPED MOD folder nesting exceeds 32: "+it->path().string());
                continue;
            }
            if (!it->is_regular_file() || it->is_symlink()) continue;
            auto extension=it->path().extension().string();
            std::transform(extension.begin(),extension.end(),extension.begin(),[](unsigned char c){return static_cast<char>(std::tolower(c));});
            if (extension!=".pak" && extension!=".utoc") continue;
            auto name=it->path().stem().string();
            std::transform(name.begin(),name.end(),name.begin(),[](unsigned char c){return static_cast<char>(std::tolower(c));});
            // These are the game's base containers, not mod package providers.
            // Do not exclude _P patches or mod containers merely named pakchunk*.
            if (it.depth()==0 && (name=="global" || name=="pakchunk0-windows" || name=="pakchunk0optional-windows")) continue;
            auto utf8=it->path().generic_u8string();
            std::string path(reinterpret_cast<const char*>(utf8.data()),utf8.size());
            if (path.find_first_of("\r\n")!=std::string::npos) {
                log("SKIPPED MOD container path contains a newline");
                continue;
            }
            if (paths.size()>=1024) {
                log("SKIPPED MOD container count exceeds 1024: "+path);
                continue;
            }
            paths.push_back(std::move(path));
            } catch (const std::exception& error) {
                log(std::string("SKIPPED MOD container inventory entry: ")+error.what());
            }
        }
        std::sort(paths.begin(),paths.end());
        std::string result; for (const auto& path:paths) {result+=path; result+='\n';}
        lua.set_string(std::string_view(result));
    } catch (const std::exception& error) { lua.set_string(std::string_view(std::string("ERROR: ")+error.what())); }
    return 1;
}

int hash_binary(const Lua& lua) {
    try {
        if (!lua.is_string(1)) throw std::runtime_error("Expected escaped bytes");
        const auto bytes=tlc::unescape_binary(lua.get_string(1));
        const auto digest=tlc::sha1_bytes(bytes);
        lua.set_string(std::string_view(reinterpret_cast<const char*>(digest.data()),digest.size()));
        return 1;
    } catch (const std::exception& error) {lua.set_nil(); lua.set_string(std::string_view(error.what())); return 2;}
}
int inflate_binary(const Lua& lua) {
    try {
        if (!lua.is_string(1) || !lua.is_integer(2)) throw std::runtime_error("Expected escaped compressed bytes and output size");
        const auto bytes=tlc::unescape_binary(lua.get_string(1));
        const auto expected=lua.get_integer(1);
        if (expected<=0 || expected>static_cast<int64_t>(tlc::binary_limit)) throw std::runtime_error("Invalid decompression size");
        const auto decoded=tlc::inflate_zlib(bytes,static_cast<size_t>(expected));
        lua.set_string(std::string_view(decoded)); return 1;
    } catch (const std::exception& error) {lua.set_nil(); lua.set_string(std::string_view(error.what())); return 2;}
}

int log_message(const Lua& lua) {
    // Logging must not turn an isolated Lua parser failure into another failure.
    try {
        if (lua.is_string(1)) log(std::string(lua.get_string(1)).substr(0, 8192));
    } catch (const std::exception&) {}
    return 0;
}

int package_records(const Lua& lua) {
    try {
        if (!lua.is_string(1)) throw std::runtime_error("Expected UTF-8 container path");
        const std::string path(lua.get_string(1));
        std::unique_ptr<char, decltype(&assetbridge_free_package_json)> result(
            assetbridge_read_packages(path.c_str()), &assetbridge_free_package_json);
        if (!result) throw std::runtime_error("Package reader returned no result");
        // Copy before releasing the Rust allocation. Lua owns its own string.
        const std::string json(result.get());
        lua.set_string(std::string_view(json));
        return 1;
    } catch (const std::exception& error) {
        lua.set_nil(); lua.set_string(std::string_view(error.what())); return 2;
    }
}

class Registrar final : public RC::CppUserModBase {
public:
    Registrar() {
        ModName = L"TLCAddonRegistrar";
        ModVersion = L"0.3.1";
        ModDescription = L"Additive primary asset registrar with native capability discovery";
        ModAuthors = L"TLC addon project";
    }
    void on_unreal_init() override {
        try {
            // Hashes are diagnostic provenance only, never version allowlists.
            try { log("Game SHA256 (informational): " + sha256(module_path(nullptr))); }
            catch (const std::exception& error) { log(std::string("Hash unavailable (continuing): ")+error.what()); }
            const auto base=reinterpret_cast<uintptr_t>(GetModuleHandleW(nullptr));
            const auto* dos=reinterpret_cast<const IMAGE_DOS_HEADER*>(base);
            const auto* nt=reinterpret_cast<const IMAGE_NT_HEADERS64*>(base+dos->e_lfanew);
            if (dos->e_magic!=IMAGE_DOS_SIGNATURE || nt->Signature!=IMAGE_NT_SIGNATURE ||
                nt->FileHeader.Machine!=IMAGE_FILE_MACHINE_AMD64)
                throw std::runtime_error("Expected a Windows x64 game image");
            std::vector<tlc::Region> regions;
            const auto* sections=IMAGE_FIRST_SECTION(nt);
            for (unsigned i=0;i<nt->FileHeader.NumberOfSections;++i) {
                const auto& s=sections[i];
                if (!(s.Characteristics & IMAGE_SCN_MEM_READ)) continue;
                // Include only committed readable spans (discarded/guard pages aren't signatures).
                uintptr_t cursor=base+s.VirtualAddress, end=cursor+s.Misc.VirtualSize;
                while (cursor<end) {
                    MEMORY_BASIC_INFORMATION info{};
                    if (!VirtualQuery(reinterpret_cast<void*>(cursor),&info,sizeof info)) break;
                    auto next=std::min(end,reinterpret_cast<uintptr_t>(info.BaseAddress)+info.RegionSize);
                    if (next<=cursor) break;
                    if (info.State==MEM_COMMIT && !(info.Protect & (PAGE_NOACCESS|PAGE_GUARD)))
                        regions.push_back({cursor,next-cursor,(s.Characteristics & IMAGE_SCN_MEM_EXECUTE)!=0});
                    cursor=next;
                }
            }
            symbols=tlc::resolve(regions);
            auto loader = GetModuleHandleW(L"UE4SS.dll");
            is_game_thread = reinterpret_cast<bool(*)()>(GetProcAddress(loader, "?IsInGameThread@Unreal@RC@@YA_NXZ"));
            if (!is_game_thread) throw std::runtime_error("Game-thread check unavailable");
            ready = true;
            log("Native capability discovery passed (15 checks); bridge ready (no assets registered yet)");
        } catch (const std::exception& error) { ready = false; log(error.what()); }
    }
    void on_lua_start(RC::StringViewType name, Lua& lua, Lua& main, Lua& async, Lua* hook) override {
        if (name != L"TLCAddonRegistrar") return;
        // register_function replaces the global by name, so repeated Lua-state references are harmless.
        for (auto state : {&lua, &main, &async, hook}) {
            if (!state) continue;
            state->register_function("TLC_RegisterPrimaryAsset", &bridge);
            state->register_function("TLC_GetManifestPaths", &discover);
            state->register_function("TLC_GetContainerPaths", &discover_containers);
            state->register_function("TLC_SHA1Escaped", &hash_binary);
            state->register_function("TLC_InflateZlibEscaped", &inflate_binary);
            state->register_function("TLC_LogMessage", &log_message);
            state->register_function("TLC_GetPackageRecords", &package_records);
        }
        log("Native function bound to registrar Lua states");
    }
};
}

extern "C" __declspec(dllexport) RC::CppUserModBase* start_mod() {
    try {
        auto loader = GetModuleHandleW(L"UE4SS.dll");
        if (!loader) throw std::runtime_error("UE4SS.dll is not loaded");
        // Windows resolves our C++ imports; check the one optional dynamic export too.
        // No maximum version, commit, or loader-file hash restriction.
        if (!GetProcAddress(loader,"?IsInGameThread@Unreal@RC@@YA_NXZ"))
            throw std::runtime_error("UE4SS lacks the required IsInGameThread capability");
        try { log("UE4SS SHA256 (informational): " + sha256(module_path(loader))); }
        catch (const std::exception& error) { log(std::string("Hash unavailable (continuing): ")+error.what()); }
        log("Starting AssetBridge 0.3.1 (UE4SS; isolated mod discovery with JSON fallback)");
        return new Registrar;
    } catch (const std::exception& error) { log(error.what()); return nullptr; }
}
extern "C" __declspec(dllexport) void uninstall_mod(RC::CppUserModBase* mod) { delete mod; }
