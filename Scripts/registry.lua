-- SPDX-License-Identifier: LicenseRef-AssetBridge-Restricted
-- Read cooked registry versions 22 (UE 5.7) and 24 (UE 5.8).
-- Only discovery metadata is retained; dependency/package data is not merged.
local B=require("binary")
local M={}
function M.read(data)
    local r=B.reader(data)
    assert(r:bytes(16)==string.char(0xe7,0x9e,0x7f,0x71,0x3a,0x49,0xb0,0xe9,0x32,0x91,0xb3,0x88,0x07,0x81,0x38,0x1b),"Invalid registry GUID")
    local version=r:u32()
    assert(version==22 or version==24,"Unsupported registry version "..version)
    assert(r:u32()==1,"Expected cooked editor-filtered registry")
    local count,size=r:count(),r:count(B.limit)
    assert(r:u64()==0xc1640000,"Unknown name hash algorithm")
    r:skip(count*8)
    local headers,strings=r:bytes(count*2),B.reader(r:bytes(size))
    local names={}
    for i=0,count-1 do
        local a,b=headers:byte(i*2+1,i*2+2)
        local wide=a>=128
        local raw=strings:bytes(((a&127)*256+b)*(wide and 2 or 1))
        names[i]=wide and B.utf16(raw) or raw
    end
    assert(strings.pos==size+1,"Name batch size mismatch")
    local function name(reader)
        local index=reader:u32(); local number=index&0x80000000~=0 and reader:u32() or 0
        local s=assert(names[index&0x7fffffff],"Name index out of range")
        return s..(number>0 and "_"..(number-1) or "")
    end
    local function align() if version==24 then r:align(16) end end
    align(); assert(r:u32()==0x12345679,"Invalid tag store header")
    local counts={}; for i=0,10 do counts[i]=r:count(B.limit) end
    r:u32() -- marshalled text byte count
    local blocks,values={},{}
    for _,i in ipairs({4,0,1,2,3,5,6,7,8,9,10}) do
        align(); local start=r.pos; local n=counts[i]
        if i==4 then
            for _=1,n do r:skip(r:count(B.limit)) end -- marshalled UTF-8 text (not FString)
        elseif i==1 or i==3 or i==10 then
            values[i]={}
            for j=0,n-1 do
                if i==3 then for _=1,4 do name(r) end
                elseif i==1 then values[i][j]=name(r)
                else values[i][j]={name(r),r:u32()} end
            end
        else r:skip(n*assert(({[0]=4,[2]=16,[5]=4,[6]=4,[7]=1,[8]=2,[9]=8})[i])) end
        blocks[i]=r.data:sub(start,r.pos-1)
    end
    assert(r:u32()==0x87654321,"Invalid tag store trailer")
    local function at(block,index,width)
        assert(index>=0 and index<counts[block],"Tag index out of range")
        return string.unpack("<I4",blocks[block],index*width+1)
    end
    local function value(packed)
        local kind,index=packed&7,packed>>3
        if kind==2 then return assert(names[at(0,index,4)],"Tag name out of range") end
        if kind==3 then return assert(values[1][index],"Tag FName out of range") end
        if kind==0 or kind==1 then
            local wide=kind==1; local offset=at(wide and 6 or 5,index,4)
            local bytes=blocks[wide and 8 or 7]; local start=offset*(wide and 2 or 1)+1
            assert(start>=1 and start<=#bytes,"Tag string offset out of range")
            if wide then
                local stop=start
                while stop<#bytes and bytes:sub(stop,stop+1)~="\0\0" do stop=stop+2 end
                assert(stop<#bytes,"Unterminated wide tag"); return B.utf16(bytes:sub(start,stop-1))
            end
            local stop=assert(bytes:find("\0",start,true),"Unterminated tag")
            return bytes:sub(start,stop-1)
        end
        error("Unsupported primary tag value type "..kind)
    end
    local result={}
    for _=1,r:count() do
        local package_path,class_package,class_name,package,object=name(r),name(r),name(r),name(r),name(r)
        local begin,high=r:u32(),r:u32()
        local pairs=high&0xffff; local numberless=high&0x80000000~=0
        local block=numberless and 9 or 10
        assert(begin<=counts[block] and pairs<=counts[block]-begin,"Tag map outside store")
        local primary_type,primary_name
        for j=begin,begin+pairs-1 do
            local key,packed
            if numberless then
                local index; index,packed=string.unpack("<I4I4",blocks[9],j*8+1)
                key=assert(names[index],"Tag key out of range")
            else key,packed=table.unpack(values[10][j]) end
            if key=="PrimaryAssetType" then primary_type=value(packed)
            elseif key=="PrimaryAssetName" then primary_name=value(packed) end
        end
        for _=1,r:count(65536) do
            name(r)
            for _=1,r:count(65536) do name(r); name(r); r:fstring() end
        end
        r:skip(r:count(65536)*4); r:u32() -- chunks, flags
        if primary_type=="Item" or primary_type=="Skill" then
            assert(#result<65536,"Registry primary count exceeds 65536")
            assert(primary_name and primary_name~="","Missing primary name")
            result[#result+1]={type=primary_type,id=primary_type..":"..primary_name,path=package.."."..object,
                class=class_package.."."..class_name,package=package,package_path=package_path}
        end
    end
    -- Dependency data is length-prefixed and irrelevant to primary discovery.
    -- Accept nonempty graphs instead of requiring our vanilla's empty tail.
    r:skip(r:u64()); r:u32() -- package data count; its version-specific payload is intentionally opaque
    return result
end
return M
