// SPDX-License-Identifier: LicenseRef-AssetBridge-Restricted
#pragma once
#include <windows.h>
#include <bcrypt.h>
#include <array>
#include <algorithm>
#include <string>
#include <string_view>
#include <stdexcept>
#include "vendor/miniz/miniz_tinfl.h"
namespace tlc {
constexpr size_t binary_limit = 64 * 1024 * 1024;
// LuaMadeSimple::get_string uses lua_tostring without a length in the supported
// SDKs. Escape NUL and SOH in Lua so its string_view cannot silently truncate.
inline std::string unescape_binary(std::string_view input) {
    if (input.size() > binary_limit * 2) throw std::runtime_error("Encoded input exceeds limit");
    std::string out; out.reserve((std::min)(input.size(), binary_limit));
    for (size_t i=0; i<input.size(); ++i) {
        char c=input[i];
        if (c==1) {
            if (++i==input.size() || (input[i]!=1 && input[i]!=2)) throw std::runtime_error("Invalid binary escape");
            c=static_cast<char>(input[i]-1);
        }
        if (out.size()==binary_limit) throw std::runtime_error("Binary input exceeds limit");
        out.push_back(c);
    }
    return out;
}
inline std::array<unsigned char,20> sha1_bytes(std::string_view input) {
    if (input.size()>binary_limit) throw std::runtime_error("Hash input exceeds limit");
    BCRYPT_ALG_HANDLE algorithm{}; BCRYPT_HASH_HANDLE hash{};
    if (BCryptOpenAlgorithmProvider(&algorithm,BCRYPT_SHA1_ALGORITHM,nullptr,0)<0) throw std::runtime_error("SHA1 unavailable");
    auto status=BCryptCreateHash(algorithm,&hash,nullptr,0,nullptr,0,0);
    if (status>=0) status=BCryptHashData(hash,reinterpret_cast<PUCHAR>(const_cast<char*>(input.data())),static_cast<ULONG>(input.size()),0);
    std::array<unsigned char,20> digest{};
    if (status>=0) status=BCryptFinishHash(hash,digest.data(),static_cast<ULONG>(digest.size()),0);
    if (hash) BCryptDestroyHash(hash);
    BCryptCloseAlgorithmProvider(algorithm,0);
    if (status<0) throw std::runtime_error("SHA1 failed");
    return digest;
}
inline std::string inflate_zlib(std::string_view input,size_t expected) {
    if (input.size()>binary_limit || expected==0 || expected>binary_limit) throw std::runtime_error("Decompression size exceeds limit");
    std::string output(expected,'\0');
    tinfl_decompressor state{}; tinfl_init(&state);
    size_t consumed=input.size(), produced=output.size();
    auto* destination=reinterpret_cast<mz_uint8*>(output.data());
    const auto status=tinfl_decompress(&state,reinterpret_cast<const mz_uint8*>(input.data()),&consumed,
        destination,destination,&produced,TINFL_FLAG_PARSE_ZLIB_HEADER|TINFL_FLAG_USING_NON_WRAPPING_OUTPUT_BUF);
    if (status!=TINFL_STATUS_DONE || consumed!=input.size() || produced!=expected)
        throw std::runtime_error("Invalid zlib stream, checksum or output length");
    return output;
}
}
