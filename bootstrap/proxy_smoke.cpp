// Developer-only proxy test. Never distributed to users.
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <winver.h>
#include <thread>
#include <vector>
#include <cstdio>
int wmain(int argc,wchar_t** argv) {
    if (argc!=2) return 2;
    wchar_t system[MAX_PATH];GetSystemDirectoryW(system,MAX_PATH);wcscat_s(system,L"\\kernel32.dll");
    DWORD ignored=0;DWORD n=GetFileVersionInfoSizeW(system,&ignored);
    if (!n) return 3;
    std::vector<unsigned char> info(n);
    if (!GetFileVersionInfoW(system,0,n,info.data())) return 4;
    VS_FIXEDFILEINFO* fixed=nullptr;UINT size=0;
    if (!VerQueryValueW(info.data(),L"\\",reinterpret_cast<void**>(&fixed),&size) || !fixed || fixed->dwSignature!=0xfeef04bd) return 5;
    auto scan=[&]{WIN32_FIND_DATAW data;HANDLE h=FindFirstFileW(argv[1],&data);if(h!=INVALID_HANDLE_VALUE)FindClose(h);};
    std::thread a(scan),b(scan);a.join();b.join();
    wchar_t language[128];if (!VerLanguageNameW(0x0409,language,128)) return 6;
    puts("PASS Windows version forwarding and concurrent startup gate");return 0;
}
