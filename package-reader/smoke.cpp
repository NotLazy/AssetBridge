// Offline C++/Rust ABI smoke test. Does not load UE4SS or execute game code.
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <iostream>
#include <memory>
#include <stdexcept>
#include <string>
extern "C" char* assetbridge_read_packages(const char* path);
extern "C" void assetbridge_free_package_json(char* value);

int wmain(int argc, wchar_t** argv) {
    try {
        if (argc!=2) throw std::runtime_error("Expected one container path or --null");
        const bool null_path=std::wstring(argv[1])==L"--null";
        const auto count=WideCharToMultiByte(CP_UTF8,WC_ERR_INVALID_CHARS,argv[1],-1,nullptr,0,nullptr,nullptr);
        if (!count) throw std::runtime_error("Cannot encode UTF-8 input path");
        std::string path(static_cast<size_t>(count),'\0');
        if (!WideCharToMultiByte(CP_UTF8,WC_ERR_INVALID_CHARS,argv[1],-1,path.data(),count,nullptr,nullptr))
            throw std::runtime_error("Cannot encode UTF-8 input path");
        std::unique_ptr<char,decltype(&assetbridge_free_package_json)> result(
            assetbridge_read_packages(null_path?nullptr:path.c_str()),&assetbridge_free_package_json);
        if (!result) throw std::runtime_error("Reader returned no JSON allocation");
        std::cout<<result.get()<<'\n';
        return 0;
    } catch (const std::exception& error) {
        std::cerr<<error.what()<<'\n';
        return 1;
    }
}
