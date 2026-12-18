// SPDX-License-Identifier: LicenseRef-AssetBridge-Restricted
// Named Windows imports only. No Unreal symbols, executable hashes or game offsets.
#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#include <cwchar>
#include <cstring>
#include <iterator>
#include <cstdint>
extern "C" int AssetBridgeRun(const wchar_t*, size_t);
static wchar_t voyage[32768], paks[32768], lock_path[32768];
static INIT_ONCE generation_once=INIT_ONCE_STATIC_INIT;
static HANDLE lifetime_lock;
static volatile LONG ready=0;
static decltype(&CreateFileW) real_create;
static decltype(&FindFirstFileW) real_find;
static decltype(&FindFirstFileExW) real_find_ex;
static decltype(&GetFileAttributesW) real_attrs;
static decltype(&GetFileAttributesExW) real_attrs_ex;
static void fatal() {
    MessageBoxW(nullptr,L"AssetBridge could not prepare addon compatibility. The game will close to avoid loading stale data.\n\nClose other running copies of the game, then see Voyage\\Saved\\AssetBridge\\AssetBridge.log.",L"AssetBridge",MB_OK|MB_ICONERROR);
    ExitProcess(1);
}
static BOOL CALLBACK generate(PINIT_ONCE,PVOID,PVOID*) {
    // Keep this handle for the whole game session: another process must not replace mounted files.
    lifetime_lock=CreateFileW(lock_path,GENERIC_READ|GENERIC_WRITE,0,nullptr,OPEN_ALWAYS,FILE_ATTRIBUTE_TEMPORARY|FILE_FLAG_DELETE_ON_CLOSE,nullptr);
    if (lifetime_lock==INVALID_HANDLE_VALUE || !AssetBridgeRun(voyage,wcslen(voyage))) fatal();
    InterlockedExchange(&ready,1);
    return TRUE;
}
static void gate(LPCWSTR path) {
    if (!path || InterlockedCompareExchange(&ready,0,0)) return;
    DWORD saved=GetLastError();
    wchar_t full[32768];
    const DWORD n=GetFullPathNameW(path,DWORD(std::size(full)),full,nullptr);
    if (n && n<std::size(full)) {
        for (auto* c=full;*c;++c) if (*c==L'/') *c=L'\\';
        const size_t length=wcslen(paks);
        if (!_wcsnicmp(full,paks,length) && (full[length]==0 || full[length]==L'\\'))
            InitOnceExecuteOnce(&generation_once,generate,nullptr,nullptr);
    }
    SetLastError(saved);
}
static HANDLE WINAPI bridge_create(LPCWSTR n,DWORD a,DWORD s,LPSECURITY_ATTRIBUTES sa,DWORD c,DWORD f,HANDLE t) {gate(n);return real_create(n,a,s,sa,c,f,t);}
static HANDLE WINAPI bridge_find(LPCWSTR n,LPWIN32_FIND_DATAW d) {gate(n);return real_find(n,d);}
static HANDLE WINAPI bridge_find_ex(LPCWSTR n,FINDEX_INFO_LEVELS l,LPVOID d,FINDEX_SEARCH_OPS s,LPVOID f,DWORD flags) {gate(n);return real_find_ex(n,l,d,s,f,flags);}
static DWORD WINAPI bridge_attrs(LPCWSTR n) {gate(n);return real_attrs(n);}
static BOOL WINAPI bridge_attrs_ex(LPCWSTR n,GET_FILEEX_INFO_LEVELS l,LPVOID d) {gate(n);return real_attrs_ex(n,l,d);}
template<class T> static bool install(IMAGE_THUNK_DATA64* slot,T target,T& original) {
    DWORD protect;
    if (!VirtualProtect(&slot->u1.Function,sizeof(void*),PAGE_READWRITE,&protect)) return false;
    original=reinterpret_cast<T>(slot->u1.Function);
    InterlockedExchangePointer(reinterpret_cast<void* volatile*>(&slot->u1.Function),reinterpret_cast<void*>(target));
    DWORD ignored;VirtualProtect(&slot->u1.Function,sizeof(void*),protect,&ignored);return true;
}
BOOL WINAPI DllMain(HINSTANCE instance,DWORD reason,LPVOID) {
    if (reason!=DLL_PROCESS_ATTACH) return TRUE;
    DWORD n=GetModuleFileNameW(instance,voyage,DWORD(std::size(voyage)));
    if (!n || n>=std::size(voyage)) return FALSE;
    wcscpy_s(lock_path,voyage);auto* end=wcsrchr(lock_path,L'\\');if (!end) return FALSE;
    wcscpy_s(end+1,std::size(lock_path)-(end+1-lock_path),L"AssetBridge.lock");
    for (unsigned i=0;i<3;++i) {end=wcsrchr(voyage,L'\\');if (!end) return FALSE;*end=0;}
    wcscpy_s(paks,voyage);wcscat_s(paks,L"\\Content\\Paks");
    auto base=reinterpret_cast<unsigned char*>(GetModuleHandleW(nullptr));
    auto dos=reinterpret_cast<IMAGE_DOS_HEADER*>(base);
    if (dos->e_magic!=IMAGE_DOS_SIGNATURE) return FALSE;
    auto nt=reinterpret_cast<IMAGE_NT_HEADERS64*>(base+dos->e_lfanew);
    if (nt->Signature!=IMAGE_NT_SIGNATURE || nt->OptionalHeader.Magic!=IMAGE_NT_OPTIONAL_HDR64_MAGIC) return FALSE;
    const auto rva=nt->OptionalHeader.DataDirectory[IMAGE_DIRECTORY_ENTRY_IMPORT].VirtualAddress;
    if (!rva) return FALSE;
    unsigned installed=0;
    for (auto desc=reinterpret_cast<IMAGE_IMPORT_DESCRIPTOR*>(base+rva);desc->Name;++desc) {
        if (!desc->OriginalFirstThunk) continue;
        auto name=reinterpret_cast<IMAGE_THUNK_DATA64*>(base+desc->OriginalFirstThunk);
        auto slot=reinterpret_cast<IMAGE_THUNK_DATA64*>(base+desc->FirstThunk);
        for (;name->u1.AddressOfData;++name,++slot) {
            if (IMAGE_SNAP_BY_ORDINAL64(name->u1.Ordinal)) continue;
            auto text=reinterpret_cast<IMAGE_IMPORT_BY_NAME*>(base+name->u1.AddressOfData)->Name;
            if (!strcmp(text,"CreateFileW")) installed+=install(slot,&bridge_create,real_create);
            if (!strcmp(text,"FindFirstFileW")) installed+=install(slot,&bridge_find,real_find);
            if (!strcmp(text,"FindFirstFileExW")) installed+=install(slot,&bridge_find_ex,real_find_ex);
            if (!strcmp(text,"GetFileAttributesW")) installed+=install(slot,&bridge_attrs,real_attrs);
            if (!strcmp(text,"GetFileAttributesExW")) installed+=install(slot,&bridge_attrs_ex,real_attrs_ex);
        }
    }
    return installed && (real_find || real_find_ex);
}
static INIT_ONCE system_once=INIT_ONCE_STATIC_INIT;
static HMODULE system_version;
static BOOL CALLBACK load_system(PINIT_ONCE,PVOID,PVOID*) {
    wchar_t path[MAX_PATH];const UINT n=GetSystemDirectoryW(path,MAX_PATH);
    if (!n || n+13>=MAX_PATH) return FALSE;
    wcscat_s(path,L"\\version.dll");system_version=LoadLibraryExW(path,nullptr,LOAD_LIBRARY_SEARCH_SYSTEM32);
    return system_version!=nullptr;
}
static const char* exports[]={"GetFileVersionInfoA","GetFileVersionInfoByHandle","GetFileVersionInfoExA","GetFileVersionInfoExW",
    "GetFileVersionInfoSizeA","GetFileVersionInfoSizeExA","GetFileVersionInfoSizeExW","GetFileVersionInfoSizeW","GetFileVersionInfoW",
    "VerFindFileA","VerFindFileW","VerInstallFileA","VerInstallFileW","VerLanguageNameA","VerLanguageNameW","VerQueryValueA","VerQueryValueW"};
extern "C" FARPROC BridgeSystemProc(unsigned index) {
    if (index>=std::size(exports) || !InitOnceExecuteOnce(&system_once,load_system,nullptr,nullptr)) ExitProcess(1);
    FARPROC result=GetProcAddress(system_version,exports[index]);if (!result) ExitProcess(1);return result;
}
