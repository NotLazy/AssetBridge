-- SPDX-License-Identifier: LicenseRef-AssetBridge-Restricted
-- Bounded little-endian readers. No input is executed or extracted to disk.
local M = {limit = 64 * 1024 * 1024, count_limit = 1000000}
function M.escape(bytes) return (bytes:gsub("[%z\1]", {["\0"]="\1\1",["\1"]="\1\2"})) end
function M.utf16(s)
    assert(#s % 2 == 0, "Odd UTF-16 length")
    local out, i = {}, 1
    while i <= #s do
        local c; c, i = string.unpack("<I2", s, i)
        if c >= 0xd800 and c <= 0xdbff then
            local low; low, i = string.unpack("<I2", s, i)
            assert(low >= 0xdc00 and low <= 0xdfff, "Invalid UTF-16 surrogate")
            c = 0x10000 + (c - 0xd800) * 1024 + low - 0xdc00
        else assert(c < 0xdc00 or c > 0xdfff, "Unpaired UTF-16 surrogate") end
        out[#out+1] = utf8.char(c)
    end
    return table.concat(out)
end
function M.reader(data)
    assert(#data <= M.limit, "Binary input exceeds 64 MiB")
    local r = {data=data, pos=1}
    function r:skip(n)
        assert(math.type(n) == "integer" and n >= 0 and n <= #self.data - self.pos + 1, "Truncated binary input")
        self.pos = self.pos + n
    end
    function r:bytes(n) local start=self.pos; self:skip(n); return self.data:sub(start,self.pos-1) end
    function r:unpack(fmt, n)
        local start=self.pos; self:skip(n); return (string.unpack("<"..fmt,self.data,start))
    end
    function r:u8() return self:unpack("I1",1) end
    function r:u32() return self:unpack("I4",4) end
    function r:i32() return self:unpack("i4",4) end
    function r:u64() local n=self:unpack("i8",8); assert(n>=0,"Oversized unsigned offset"); return n end
    function r:count(max) local n=self:u32(); assert(n <= (max or M.count_limit),"Binary count exceeds limit"); return n end
    function r:align(n) self:skip((-(self.pos-1)) % n) end
    function r:fstring()
        local n=self:i32(); assert(math.abs(n)<=M.limit/2,"String exceeds limit")
        if n==0 then return "" end
        local s=self:bytes(math.abs(n)*(n<0 and 2 or 1))
        if n<0 then s=M.utf16(s) end
        assert(s:sub(-1)=="\0","Unterminated FString")
        s=s:sub(1,-2); assert(not s:find("\0",1,true),"Embedded NUL in FString")
        return s
    end
    return r
end
function M.with_file(path, callback)
    local f=assert(io.open(path,"rb"),"Cannot open "..path)
    local size=assert(f:seek("end"))
    local function read(offset,n)
        assert(math.type(offset)=="integer" and math.type(n)=="integer" and offset>=0 and n>=0 and n<=M.limit and offset<=size and n<=size-offset,"File range exceeds limits")
        assert(f:seek("set",offset)); if n==0 then return "" end
        local bytes=assert(f:read(n)); assert(#bytes==n,"Truncated file read"); return bytes
    end
    local ok,result=pcall(callback,read,size)
    f:close(); if not ok then error(result,0) end
    return result
end
return M
