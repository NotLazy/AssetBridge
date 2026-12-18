// SPDX-License-Identifier: LicenseRef-AssetBridge-Restricted
// Standalone Lua runner: exercises the SAME native codecs as the shipped DLL.
#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include "binary_helpers.hpp"
extern "C" {
#include <lua.h>
#include <lualib.h>
#include <lauxlib.h>
}
#include <iostream>
int hash_bytes(lua_State* state) {
    try {
        const auto bytes=tlc::unescape_binary(luaL_checkstring(state,1));
        const auto digest=tlc::sha1_bytes(bytes);
        lua_pushlstring(state,reinterpret_cast<const char*>(digest.data()),digest.size()); return 1;
    } catch (const std::exception& e) {lua_pushnil(state);lua_pushstring(state,e.what());return 2;}
}
int inflate_bytes(lua_State* state) {
    try {
        const auto bytes=tlc::unescape_binary(luaL_checkstring(state,1));
        const auto expected=luaL_checkinteger(state,2);
        if (expected<=0) throw std::runtime_error("Invalid decompression size");
        const auto result=tlc::inflate_zlib(bytes,static_cast<size_t>(expected));
        lua_pushlstring(state,result.data(),result.size()); return 1;
    } catch (const std::exception& e) {lua_pushnil(state);lua_pushstring(state,e.what());return 2;}
}
int main(int argc,char** argv) {
    if (argc<2) return 2;
    auto* state=luaL_newstate(); if (!state) return 2;
    luaL_openlibs(state);
    lua_pushcfunction(state,hash_bytes);lua_setglobal(state,"TLC_SHA1Escaped");
    lua_pushcfunction(state,inflate_bytes);lua_setglobal(state,"TLC_InflateZlibEscaped");
    lua_newtable(state);
    for (int i=1;i<argc;++i) {lua_pushstring(state,argv[i]);lua_rawseti(state,-2,i-1);}
    lua_setglobal(state,"arg");
    const int status=luaL_dofile(state,argv[1]);
    if (status) std::cerr<<lua_tostring(state,-1)<<'\n';
    lua_close(state);return status ? 1 : 0;
}
