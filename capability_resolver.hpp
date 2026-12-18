// SPDX-License-Identifier: LicenseRef-AssetBridge-Restricted
#pragma once
#include "capabilities.generated.hpp"
#include <algorithm>
#include <cstring>
#include <stdexcept>
#include <string>
#include <vector>

namespace tlc {
struct Region { uintptr_t begin; size_t size; bool executable; };
using Symbols = std::array<uintptr_t, static_cast<size_t>(Symbol::count)>;
inline uintptr_t address(const Symbols& symbols, Symbol symbol) { return symbols.at(static_cast<size_t>(symbol)); }
inline bool contains(const std::vector<Region>& regions, uintptr_t pointer, size_t size, bool code = false) {
    for (const auto& r : regions)
        if ((!code || r.executable) && pointer >= r.begin && pointer-r.begin <= r.size && size <= r.size-(pointer-r.begin)) return true;
    return false;
}
inline bool matches(uintptr_t pointer, const Capability& cap) {
    const auto* bytes = reinterpret_cast<const uint8_t*>(pointer);
    bool exact=true;
    for (size_t i=0; i<cap.size; ++i)
        if (cap.pattern[i]>=0 && bytes[i]!=cap.pattern[i]) { exact=false; break; }
    if (exact) return true;
    // MSVC lays out its thread-local static initialization epoch differently
    // between otherwise identical builds. This immediate is an offset into the
    // module's TLS block, never an FAssetData/UObject member or a vtable slot.
    // Retain the full reviewed baseline and permit a second match only when the
    // complete surrounding TLS instruction sequence and every other fixed byte
    // match. Object layout and engine instruction changes remain fail-closed.
    if (std::strcmp(cap.name,"create_core")!=0) return false;
    constexpr int16_t context[]={0x65,0x48,0x8b,0x04,0x25,0x58,0,0,0,0xba,
                                -1,-1,-1,-1,0x48,0x8b,0x04,0xc8,0x8b,0x0c,0x02};
    size_t epoch=cap.size;
    for (size_t start=0; start+std::size(context)<=cap.size; ++start) {
        bool same=true;
        for (size_t j=0; j<std::size(context); ++j)
            if (context[j]>=0 && cap.pattern[start+j]!=context[j]) { same=false; break; }
        if (same) {
            if (epoch!=cap.size) return false; // An ambiguous context is not reviewed.
            epoch=start+10;
        }
    }
    if (epoch==cap.size) return false;
    for (size_t i=0; i<cap.size; ++i)
        if (!(i>=epoch && i<epoch+4) && cap.pattern[i]>=0 && bytes[i]!=cap.pattern[i]) return false;
    return true;
}
inline uintptr_t find_unique(const std::vector<Region>& regions, const Capability& cap) {
    // A fixed anchor avoids comparing the full fingerprint at every byte.
    size_t best_begin=0, best_size=0;
    for (size_t i=0; i<cap.size;) {
        if (cap.pattern[i]<0) { ++i; continue; }
        size_t start=i;
        while (i<cap.size && cap.pattern[i]>=0) ++i;
        if (i-start>best_size) { best_begin=start; best_size=i-start; }
    }
    if (!best_size) throw std::runtime_error("Empty discovery fingerprint");
    std::vector<uint8_t> anchor;
    for (size_t i=0; i<best_size; ++i) anchor.push_back(static_cast<uint8_t>(cap.pattern[best_begin+i]));
    uintptr_t found=0;
    for (const auto& r : regions) {
        if (!r.executable || r.size<cap.size) continue;
        const auto* first=reinterpret_cast<const uint8_t*>(r.begin);
        const auto* end=first+r.size;
        auto* cursor=first+best_begin;
        while (cursor<end) {
            const auto* hit=std::search(cursor,end,anchor.begin(),anchor.end());
            if (hit==end) break;
            const auto candidate=reinterpret_cast<uintptr_t>(hit-best_begin);
            if (contains(regions,candidate,cap.size,true) && matches(candidate,cap)) {
                if (found) throw std::runtime_error(std::string("Ambiguous native capability: ")+cap.name);
                found=candidate;
            }
            cursor=hit+1;
        }
    }
    if (!found) throw std::runtime_error(std::string("Native capability not found: ")+cap.name);
    return found;
}
inline Symbols resolve(const std::vector<Region>& regions) {
    Symbols result{};
    for (size_t i=0; i<capabilities.size(); ++i) {
        const auto& cap=capabilities[i];
        uintptr_t target{};
        if (cap.source==Source::scan) target=find_unique(regions,cap);
        else {
            const auto parent=address(result,cap.parent);
            if (!parent || !contains(regions,parent+cap.offset,cap.source==Source::relative?4:8))
                throw std::runtime_error(std::string("Invalid capability reference: ")+cap.name);
            if (cap.source==Source::relative) {
                int32_t delta{};
                std::memcpy(&delta,reinterpret_cast<const void*>(parent+cap.offset),4);
                target=parent+cap.next+delta;
            } else std::memcpy(&target,reinterpret_cast<const void*>(parent+cap.offset),8);
            if (!contains(regions,target,cap.size?cap.size:8,cap.size!=0) || !matches(target,cap))
                throw std::runtime_error(std::string("Native capability/layout differs: ")+cap.name);
        }
        result[i]=target;
    }
    return result;
}
}
