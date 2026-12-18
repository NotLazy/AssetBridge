// Read-only/offline discovery tests. Never loads or executes game/UE4SS code.
#define NOMINMAX
#include <windows.h>
#include "capability_resolver.hpp"
#include <fstream>
#include <iostream>
#include <iterator>

void require(bool result, const char* message) { if (!result) throw std::runtime_error(message); }
template<class F> void rejects(F action, const char* fragment) {
    try { action(); } catch (const std::runtime_error& error) {
        require(std::string(error.what()).find(fragment)!=std::string::npos,"Wrong rejection diagnostic"); return;
    }
    throw std::runtime_error("Expected rejection did not occur");
}

void synthetic() {
    std::vector<uint8_t> bytes(65536,0xcc);
    const auto base=reinterpret_cast<uintptr_t>(bytes.data());
    tlc::Symbols locations{};
    // Arbitrary new order/spacing, not offsets from the original executable.
    for (size_t i=0;i<locations.size();++i) locations[i]=base+4096+(locations.size()-i)*2048;
    for (size_t i=0;i<locations.size();++i) {
        const auto& c=tlc::capabilities[i];
        auto* out=reinterpret_cast<uint8_t*>(locations[i]);
        for (size_t j=0;j<c.size;++j) out[j]=c.pattern[j]<0?0x37:static_cast<uint8_t>(c.pattern[j]);
    }
    for (size_t i=0;i<locations.size();++i) {
        const auto& c=tlc::capabilities[i];
        if (c.source==tlc::Source::scan) continue;
        const auto parent=tlc::address(locations,c.parent);
        if (c.source==tlc::Source::relative) {
            const auto delta=static_cast<int32_t>(locations[i]-(parent+c.next));
            std::memcpy(reinterpret_cast<void*>(parent+c.offset),&delta,4);
        } else std::memcpy(reinterpret_cast<void*>(parent+c.offset),&locations[i],8);
    }
    std::vector<tlc::Region> regions={{base,bytes.size(),true}};
    require(tlc::resolve(regions)==locations,"Relocated function discovery differs");
    std::cout<<"PASS relocated functions, relative calls, globals and vtable targets\n";
    auto* core=reinterpret_cast<uint8_t*>(tlc::address(locations,tlc::Symbol::create_core));
    const auto& core_cap=tlc::capabilities[static_cast<size_t>(tlc::Symbol::create_core)];
    const std::array<uint8_t,10> tls_context={0x65,0x48,0x8b,0x04,0x25,0x58,0,0,0,0xba};
    auto* tls=std::search(core,core+core_cap.size,tls_context.begin(),tls_context.end());
    require(tls!=core+core_cap.size,"Reviewed TLS context missing from baseline");
    uint32_t old_epoch{}; std::memcpy(&old_epoch,tls+10,4);
    const uint32_t new_epoch=old_epoch+0x60;
    std::memcpy(tls+10,&new_epoch,4);
    require(tlc::resolve(regions)==locations,"Compiler TLS epoch relocation rejected");
    std::cout<<"PASS compiler TLS epoch offset changes inside exact reviewed instruction context\n";
    tls[9]^=1;
    rejects([&]{tlc::resolve(regions);},"Native capability/layout differs: create_core");
    tls[9]^=1;
    // The constructor's first destination member offset is still immutable.
    const std::array<uint8_t,3> member_write={0xc7,0x41,0x30};
    auto* member=std::search(core,core+core_cap.size,member_write.begin(),member_write.end());
    require(member!=core+core_cap.size,"Reviewed FAssetData member write missing");
    member[2]^=4;
    rejects([&]{tlc::resolve(regions);},"Native capability/layout differs: create_core");
    member[2]^=4;
    std::memcpy(tls+10,&old_epoch,4);
    require(tlc::resolve(regions)==locations,"Baseline capability restoration failed");
    std::cout<<"PASS TLS instruction and FAssetData layout mutations remain rejected\n";
    const auto target=tlc::address(locations,tlc::Symbol::register_primary);
    auto* first=reinterpret_cast<uint8_t*>(target);
    const auto saved=*first; *first^=1;
    rejects([&]{tlc::resolve(regions);},"Native capability/layout differs: register_primary"); *first=saved;
    std::cout<<"PASS changed registration instructions rejected before any native call\n";
    const auto root=tlc::address(locations,tlc::Symbol::create_exec);
    std::memcpy(bytes.data(),reinterpret_cast<const void*>(root),tlc::capabilities[0].size);
    rejects([&]{tlc::resolve(regions);},"Ambiguous native capability: create_exec");
    std::fill_n(bytes.data(),tlc::capabilities[0].size,uint8_t{0xcc});
    std::cout<<"PASS ambiguous discovery rejected\n";
    *reinterpret_cast<uint8_t*>(root)^=1;
    rejects([&]{tlc::resolve(regions);},"Native capability not found: create_exec");
    *reinterpret_cast<uint8_t*>(root)^=1;
    std::cout<<"PASS missing discovery rejected\n";
    const auto& reference=tlc::capabilities[1];
    const int32_t outside=0x10000000;
    std::memcpy(reinterpret_cast<void*>(root+reference.offset),&outside,4);
    rejects([&]{tlc::resolve(regions);},"Native capability/layout differs: create_data");
    std::cout<<"PASS out-of-image relative target rejected\n";
    require(!tlc::contains(regions,base+bytes.size()-2,8),"Out-of-range read accepted");
    require(!tlc::contains(regions,base-1,8),"Before-region read accepted");
    std::cout<<"PASS bounds checks\n";
}

void real_image(const char* path) {
    std::ifstream stream(path,std::ios::binary);
    require(bool(stream),"Cannot read executable");
    std::vector<uint8_t> file((std::istreambuf_iterator<char>(stream)),{});
    require(file.size()>4096,"Invalid PE input");
    const auto* dos=reinterpret_cast<const IMAGE_DOS_HEADER*>(file.data());
    const auto* nt=reinterpret_cast<const IMAGE_NT_HEADERS64*>(file.data()+dos->e_lfanew);
    require(nt->Signature==IMAGE_NT_SIGNATURE && nt->FileHeader.Machine==IMAGE_FILE_MACHINE_AMD64,"Expected x64 PE");
    std::vector<uint8_t> mapped(nt->OptionalHeader.SizeOfImage,0);
    const auto base=reinterpret_cast<uintptr_t>(mapped.data());
    std::memcpy(mapped.data(),file.data(),nt->OptionalHeader.SizeOfHeaders);
    const auto* sections=IMAGE_FIRST_SECTION(nt);
    std::vector<tlc::Region> regions;
    for (unsigned i=0;i<nt->FileHeader.NumberOfSections;++i) {
        const auto& s=sections[i];
        require(s.PointerToRawData+size_t(s.SizeOfRawData)<=file.size(),"Truncated section");
        require(s.VirtualAddress+size_t(s.SizeOfRawData)<=mapped.size(),"Section out of bounds");
        std::memcpy(mapped.data()+s.VirtualAddress,file.data()+s.PointerToRawData,s.SizeOfRawData);
        if (s.Characteristics & IMAGE_SCN_MEM_READ)
            regions.push_back({base+s.VirtualAddress,s.Misc.VirtualSize,(s.Characteristics & IMAGE_SCN_MEM_EXECUTE)!=0});
    }
    // Apply normal ASLR fixups to vtable pointers in this non-executable byte buffer.
    const auto reloc=nt->OptionalHeader.DataDirectory[IMAGE_DIRECTORY_ENTRY_BASERELOC];
    size_t cursor=reloc.VirtualAddress;
    while(cursor<reloc.VirtualAddress+reloc.Size) {
        auto* block=reinterpret_cast<const IMAGE_BASE_RELOCATION*>(mapped.data()+cursor);
        require(block->SizeOfBlock>=8,"Bad relocation block");
        const auto* entries=reinterpret_cast<const uint16_t*>(block+1);
        for(size_t i=0;i<(block->SizeOfBlock-8)/2;++i) {
            if(entries[i]>>12!=IMAGE_REL_BASED_DIR64) continue;
            auto* slot=mapped.data()+block->VirtualAddress+(entries[i]&0xfff);
            uint64_t value; std::memcpy(&value,slot,8);
            value+=base-nt->OptionalHeader.ImageBase; std::memcpy(slot,&value,8);
        }
        cursor+=block->SizeOfBlock;
    }
    const auto result=tlc::resolve(regions);
    for(size_t i=0;i<result.size();++i)
        std::cout<<tlc::capabilities[i].name<<" RVA=0x"<<std::hex<<result[i]-base<<std::dec<<"\n";
    // Metadata/version changes outside native capabilities must not affect discovery.
    mapped[0x40]^=0x12;
    require(tlc::resolve(regions)==result,"Unrelated metadata change affected discovery");
    std::cout<<"PASS real executable discovery and unrelated metadata change (no code executed)\n";
}
int main(int argc,char** argv) {
    try { synthetic(); if(argc>1) real_image(argv[1]); return 0; }
    catch(const std::exception& error) { std::cerr<<error.what()<<"\n";return 1; }
}
