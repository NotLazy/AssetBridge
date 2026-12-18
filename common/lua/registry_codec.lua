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
    local blocks,values,texts={},{},{}
    for _,i in ipairs({4,0,1,2,3,5,6,7,8,9,10}) do
        align(); local start=r.pos; local n=counts[i]
        if i==4 then
            for j=0,n-1 do texts[j]=r:bytes(r:count(B.limit)) end
        elseif i==1 or i==3 or i==10 then
            values[i]={}
            for j=0,n-1 do
                if i==3 then values[i][j]={name(r),name(r),name(r),name(r)}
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
    local function typed(packed)
        local kind,index=packed&7,packed>>3
        if kind==2 then return {kind,(assert(names[at(0,index,4)],"Tag name out of range"))} end
        if kind==3 then return {kind,(assert(values[1][index],"Tag FName out of range"))} end
        if kind==4 then
            assert(index<counts[2],"Export path out of range")
            local out={}; for j=0,3 do out[#out+1]=assert(names[string.unpack("<I4",blocks[2],index*16+j*4+1)]) end
            return {kind,out}
        end
        if kind==5 then return {kind,(assert(values[3][index],"Export path out of range"))} end
        if kind==6 then return {kind,(assert(texts[index],"Text out of range"))} end
        if kind==0 or kind==1 then
            local wide=kind==1; local offset=at(wide and 6 or 5,index,4)
            local bytes=blocks[wide and 8 or 7]; local start=offset*(wide and 2 or 1)+1
            assert(start>=1 and start<=#bytes,"Tag string offset out of range")
            if wide then
                local stop=start
                while stop<#bytes and bytes:sub(stop,stop+1)~="\0\0" do stop=stop+2 end
                assert(stop<#bytes,"Unterminated wide tag"); return {kind,bytes:sub(start,stop-1)}
            end
            local stop=assert(bytes:find("\0",start,true),"Unterminated tag")
            return {kind,bytes:sub(start,stop-1)}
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
        local primary_type,primary_name,tags=nil,nil,{}
        for j=begin,begin+pairs-1 do
            local key,packed
            if numberless then
                local index; index,packed=string.unpack("<I4I4",blocks[9],j*8+1)
                key=assert(names[index],"Tag key out of range")
            else key,packed=table.unpack(values[10][j]) end
            tags[#tags+1]={key,packed}
            if key=="PrimaryAssetType" or key=="PrimaryAssetName" then
                local v=typed(packed); assert(v[1]<=3,"Invalid identity tag")
                local s=v[1]==1 and B.utf16(v[2]) or v[2]
                if key=="PrimaryAssetType" then primary_type=s else primary_name=s end
            end
        end
        local bundles={}
        for _=1,r:count(65536) do
            local bundle={name=name(r),paths={}}
            for _=1,r:count(65536) do bundle.paths[#bundle.paths+1]={name(r),name(r),r:fstring()} end
            bundles[#bundles+1]=bundle
        end
        local chunks={}; for _=1,r:count(65536) do chunks[#chunks+1]=r:u32() end
        local flags=r:u32()
        if primary_type=="Item" or primary_type=="Skill" then
            assert(#result<65536,"Registry primary count exceeds 65536")
            assert(primary_name and primary_name~="","Missing primary name")
            for _,tag in ipairs(tags) do tag[2]=typed(tag[2]) end
            result[#result+1]={type=primary_type,id=primary_type..":"..primary_name,path=package.."."..object,
                class=class_package.."."..class_name,package=package,package_path=package_path,
                object=object,class_package=class_package,class_name=class_name,tags=tags,bundles=bundles,chunks=chunks,flags=flags}
        end
    end
    -- Dependency data is length-prefixed and irrelevant to primary discovery.
    -- Accept nonempty graphs instead of requiring our vanilla's empty tail.
    r:skip(r:u64()); r:u32() -- package data count; its version-specific payload is intentionally opaque
    return result
end
local function u32(n) return string.pack("<I4",n) end
local function str(s) return u32(#s+1)..s.."\0" end
function M.write(entries,version)
    assert(version==22 or version==24)
    local names,lookup={},{}
    local function index(s)
        local i=lookup[s]; if i then return i-1 end
        assert(#s<32768,"Registry name too long"); names[#names+1]=s; lookup[s]=#names; return #names-1
    end
    local function name(s)
        local base,digits=s:match("^(.*)_(%d+)$")
        local n=digits and tonumber(digits)
        if n and n<2147483647 and tostring(n)==digits then return u32(index(base)|0x80000000)..u32(n+1) end
        return u32(index(s))
    end
    local blocks,counts={},{}; for i=0,10 do blocks[i]={}; counts[i]=0 end
    local function append(i,s,units)
        local previous=counts[i]; counts[i]=previous+(units or 1); blocks[i][#blocks[i]+1]=s; return previous
    end
    local function value(v)
        local kind,s=v[1],v[2]; local i
        if kind==0 or kind==1 then
            local wide=kind==1; local block=wide and 8 or 7
            i=append(wide and 6 or 5,u32(counts[block]))
            append(block,s..(wide and "\0\0" or "\0"),#s/(wide and 2 or 1)+1)
        elseif kind==2 then i=append(0,u32(index(s)))
        elseif kind==3 then i=append(1,name(s))
        elseif kind==4 or kind==5 then
            local parts={}; for _,n in ipairs(s) do parts[#parts+1]=kind==4 and u32(index(n)) or name(n) end
            i=append(kind==4 and 2 or 3,table.concat(parts))
        elseif kind==6 then i=append(4,u32(#s)..s)
        else error("Invalid tag kind") end
        return u32((i<<3)|kind)
    end
    local rows={}
    for _,e in ipairs(entries) do
        local row=name(e.package_path)..name(e.class_package)..name(e.class_name)..name(e.package)..name(e.object)
        local begin=counts[10]
        for _,tag in ipairs(e.tags or {}) do append(10,name(tag[1])..value(tag[2])) end
        row=row..u32(begin)..u32(#(e.tags or {}))..u32(#(e.bundles or {}))
        for _,b in ipairs(e.bundles or {}) do
            row=row..name(b.name)..u32(#b.paths)
            for _,p in ipairs(b.paths) do row=row..name(p[1])..name(p[2])..str(p[3]) end
        end
        row=row..u32(#(e.chunks or {})); for _,c in ipairs(e.chunks or {}) do row=row..u32(c) end
        rows[#rows+1]=row..u32(e.flags or 0)
    end
    local out=string.char(0xe7,0x9e,0x7f,0x71,0x3a,0x49,0xb0,0xe9,0x32,0x91,0xb3,0x88,0x07,0x81,0x38,0x1b)..u32(version)..u32(1)..AB_NameBatch(names)
    local function align() if version==24 then out=out..string.rep("\0",(-#out)%16) end end
    align(); out=out..u32(0x12345679)
    for i=0,10 do out=out..u32(counts[i]) end
    out=out..u32(#table.concat(blocks[4]))
    for _,i in ipairs({4,0,1,2,3,5,6,7,8,9,10}) do align(); out=out..table.concat(blocks[i]) end
    return out..u32(0x87654321)..u32(#rows)..table.concat(rows)..string.pack("<I8I4I4",4,0,0)
end
return M
