-- SPDX-License-Identifier: LicenseRef-AssetBridge-Restricted
-- Read-only pak/IoStore directory readers. File offsets and allocations are bounded.
local B=require("binary")
local M={}
local function hash(bytes, expected)
    assert(type(TLC_SHA1Escaped)=="function","Native SHA1 helper unavailable")
    local digest,err=TLC_SHA1Escaped(B.escape(bytes)); assert(digest,err)
    assert(digest==expected,"Pak SHA1 mismatch")
end
local function entry(r,short)
    local e={offset=r:u64(),compressed=r:u64(),size=r:u64(),method=short and r:u8() or r:u32()}
    e.hash=r:bytes(20); e.blocks={}
    if e.method~=0 then for i=1,r:count(65536) do e.blocks[i]={r:u64(),r:u64()} end end
    e.flags=r:u8(); e.block_size=r:u32()
    return e
end
function M.pak(path)
    return B.with_file(path,function(read,size)
        local footer,version,short,footer_start
        -- Modern UE paks, including both historical version-8 layouts.
        for _,candidate in ipairs({{11,221},{10,221},{8,221},{8,189},{7,61},{6,45},{5,45},{4,45},{3,44}}) do
            local v,n=table.unpack(candidate)
            if size>=n then
                local f=B.reader(read(size-n,n)); if v>=7 then f:skip(16) end
                local encrypted=v>=4 and f:u8() or 0
                if f:u32()==0x5a6f12e1 and f:u32()==v then
                    assert(encrypted==0,"Encrypted pak index requires JSON fallback")
                    footer,version,short,footer_start=f,v,n==189,size-n; break
                end
            end
        end
        assert(footer,"Unsupported pak footer (supported: 3-8, 10-11)")
        local offset,length=footer:u64(),footer:u64(); local digest=footer:bytes(20)
        assert(offset<=footer_start and length<=footer_start-offset,"Pak index overlaps footer")
        local methods={"Zlib","Gzip","Oodle"}
        if version>=8 then
            methods={}; while footer.pos<=#footer.data do methods[#methods+1]=footer:bytes(32):match("^[^%z]*") end
        end
        local bytes=read(offset,length); hash(bytes,digest)
        local r=B.reader(bytes); local mount=r:fstring(); local total=r:count()
        local files={}
        if version>=10 then
            r:u64() -- path hash seed
            if r:u32()~=0 then r:skip(36) end
            assert(r:u32()==1,"Pak lacks full directory index; use JSON fallback")
            local directory_offset,directory_size=r:u64(),r:u64(); local directory_hash=r:bytes(20)
            assert(directory_offset<=footer_start and directory_size<=footer_start-directory_offset,"Directory index overlaps footer")
            local directory=read(directory_offset,directory_size); hash(directory,directory_hash)
            local encoded=r:bytes(r:count(B.limit)); local plain={}
            for i=1,r:count() do plain[i]=entry(r,false) end
            local d=B.reader(directory)
            for _=1,d:count() do
                local dir=d:fstring():gsub("^/","")
                for _=1,d:count() do
                    local file=d:fstring(); local location=d:i32()
                    if location~=-2147483648 then
                        local e
                        if location<0 then e=assert(plain[-location],"Invalid unencoded entry")
                        else
                            local er=B.reader(encoded); er:skip(location)
                            local bits=er:u32(); local block_size=bits&63
                            if block_size==63 then er:u32() end
                            local function var(bit) return bits&(1<<bit)~=0 and er:u32() or er:u64() end
                            e={method=(bits>>23)&63,flags=(bits>>22)&1,offset=var(31),size=var(30)}
                            e.compressed=e.method~=0 and var(29) or e.size
                        end
                        local name=dir..file; assert(not files[name],"Duplicate pak filename"); files[name]=e
                    end
                end
            end
            assert(d.pos==#directory+1,"Trailing directory-index bytes")
        else
            for _=1,total do local name=r:fstring(); assert(not files[name],"Duplicate pak filename"); files[name]=entry(r,short) end
        end
        local result={files={},registries={}}; local seen,registry_bytes=0,0
        for name,e in pairs(files) do
            seen=seen+1; assert(seen<=total,"Pak index entry count mismatch")
            if e.flags&2==0 then
                local full=mount..name; result.files[#result.files+1]=full
                if full:lower():match("[/\\]assetregistry%.bin$") then
                    assert(#result.registries<16,"Too many registries in pak")
                    registry_bytes=registry_bytes+e.size; assert(registry_bytes<=B.limit,"Registry bytes exceed limit")
                    assert(e.compressed<=B.limit,"Compressed registry exceeds limit")
                    assert(e.flags&1==0,"Encrypted registry requires JSON fallback")
                    local prefix=24+(short and 1 or 4)+20
                    local header_size=prefix+5
                    if e.method~=0 then header_size=header_size+4+16*B.reader(read(e.offset+prefix,4)):count(65536) end
                    assert(e.offset<=offset and header_size<=offset-e.offset,"Pak entry overlaps index")
                    local h=B.reader(read(e.offset,header_size)); local actual=entry(h,short)
                    assert(actual.size==e.size and actual.compressed==e.compressed and actual.method==e.method and actual.flags==e.flags,"Pak entry/header mismatch")
                    assert(not e.hash or e.hash==actual.hash,"Pak index/header hash mismatch")
                    local payload
                    if e.method==0 then
                        assert(e.size==e.compressed,"Uncompressed size mismatch")
                        assert(e.size<=offset-e.offset-header_size,"Registry overlaps pak index")
                        payload=read(e.offset+header_size,e.size)
                        hash(payload,actual.hash)
                    else
                        assert(methods[e.method]=="Zlib","Unsupported registry compression "..tostring(methods[e.method]).."; use JSON fallback")
                        assert(type(TLC_InflateZlibEscaped)=="function","Native decompressor unavailable")
                        assert(actual.block_size>0 and #actual.blocks>0,"Invalid compression blocks")
                        local pieces,compressed_pieces,remaining={},{},e.size
                        local previous=e.offset+header_size
                        local compressed_total=0
                        for _,block in ipairs(actual.blocks) do
                            local first,last=block[1],block[2]
                            if version>=5 then first,last=first+e.offset,last+e.offset end
                            assert(first>=previous and last>first and last<=offset and remaining>0,"Invalid compression block range")
                            local expected=math.min(remaining,actual.block_size)
                            assert(last-first<=e.compressed-compressed_total,"Compressed block exceeds entry size")
                            local compressed=read(first,last-first)
                            compressed_pieces[#compressed_pieces+1]=compressed
                            local decoded,err=TLC_InflateZlibEscaped(B.escape(compressed),expected)
                            assert(decoded,err); assert(#decoded==expected,"Decompressed size mismatch")
                            pieces[#pieces+1]=decoded; remaining=remaining-expected; previous=last
                            compressed_total=compressed_total+last-first
                        end
                        assert(remaining==0 and compressed_total==e.compressed,"Compression totals mismatch")
                        hash(table.concat(compressed_pieces),actual.hash)
                        payload=table.concat(pieces)
                    end
                    result.registries[#result.registries+1]={path=full,data=payload}
                end
            end
        end
        table.sort(result.files)
        table.sort(result.registries,function(a,b) return a.path<b.path end)
        return result
    end)
end

function M.utoc(path)
    return B.with_file(path,function(read)
        local h=B.reader(read(0,144)); assert(h:bytes(16)=="-==--==--==--==-","Invalid IoStore magic")
        local version=h:u8(); assert(version>=2 and version<=8,"Unsupported IoStore directory version")
        h:skip(3); local header=h:u32(); assert(header==144,"Unsupported IoStore header size")
        local entries,blocks,block_width=h:count(),h:count(),h:u32(); assert(block_width==12,"Invalid IoStore block width")
        local methods,name_width=h:count(64),h:count(256); h:u32()
        local directory_size=h:count(B.limit); local partitions=h:u32()
        assert(partitions<=1,"Partitioned IoStore requires JSON fallback")
        h:skip(24); local flags=h:u8(); h:skip(3)
        assert(flags&2==0,"Encrypted IoStore index requires JSON fallback")
        assert(flags&8~=0 and directory_size>0,"IoStore directory index unavailable")
        local seeds=h:count(); h:skip(8); local overflow=h:count()
        local start=header+entries*22+blocks*block_width+methods*name_width
        if version>=4 then start=start+seeds*4 end
        if version>=5 then start=start+overflow*4 end
        if flags&4~=0 then local size=B.reader(read(start,4)):count(65536); start=start+4+size*2+blocks*20 end
        local r=B.reader(read(start,directory_size)); local mount=r:fstring()
        local dirs,files,strings={},{},{}
        for i=0,r:count()-1 do dirs[i]={r:u32(),r:u32(),r:u32(),r:u32()} end
        for i=0,r:count()-1 do files[i]={r:u32(),r:u32(),r:u32()} end
        for i=0,r:count()-1 do strings[i]=r:fstring() end
        assert(r.pos==#r.data+1,"Unexpected directory-index tail")
        local result,visited_dirs,visited_files={}, {}, {}
        local function walk(index,parent,depth)
            assert(depth<=128,"IoStore directory depth exceeds limit")
            while index~=0xffffffff do
                assert(not visited_dirs[index],"Cyclic IoStore directories"); visited_dirs[index]=true
                local d=assert(dirs[index],"Invalid IoStore directory index")
                local current=parent
                if d[1]~=0xffffffff then
                    local name=assert(strings[d[1]],"Invalid directory name")
                    if #name>0 then current=current..name.."/" end
                end
                local file=d[4]
                while file~=0xffffffff do
                    assert(not visited_files[file],"Cyclic IoStore files"); visited_files[file]=true
                    local f=assert(files[file],"Invalid IoStore file index")
                    assert(f[3]<entries,"Invalid IoStore chunk reference")
                    result[#result+1]=current..assert(strings[f[1]],"Invalid file name")
                    file=f[2]
                end
                if d[2]~=0xffffffff then walk(d[2],current,depth+1) end
                index=d[3]
            end
        end
        walk(0,mount,0); return result
    end)
end

function M.package(path)
    path=path:gsub("\\","/")
    local prefix="../../../voyage/content/"
    if path:sub(1,#prefix):lower()~=prefix or path:sub(-7):lower()~=".uasset" then return nil end
    local relative=path:sub(#prefix+1,-8)
    if relative=="" then return nil end
    if relative:find("%.%.") or relative:find("//",1,true) then return nil end
    return "/Game/"..relative
end
return M
