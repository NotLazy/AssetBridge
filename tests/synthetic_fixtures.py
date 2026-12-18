"""Independent, synthetic byte fixtures; no game files or external packer.

Registry name hashes are zero because these reader tests do not consume them.
These fixtures are parser inputs, not packages intended to be mounted by Unreal.
"""
import argparse
import hashlib
import json
from pathlib import Path
import struct
import zlib

def u32(value): return struct.pack('<I', value)
def u64(value): return struct.pack('<Q', value)
def fstring(value):
    raw = value.encode('utf-8')+b'\0'
    return struct.pack('<i', len(raw))+raw

def registry(version):
    names = ['/Game/Mods/Hyphen-Folder', '/Script/Voyage', 'VoyageItem',
             '/Game/Mods/Hyphen-Folder/DA_Item-Hyphen', 'DA_Item-Hyphen',
             'PrimaryAssetType', 'PrimaryAssetName', 'Item']
    raw_names = [name.encode() for name in names]
    strings = b''.join(raw_names)
    headers = b''.join(bytes((len(name)//256, len(name)%256)) for name in raw_names)
    out = bytearray(bytes.fromhex('e79e7f713a49b0e93291b3880781381b')+u32(version)+u32(1))
    out += u32(len(names))+u32(len(strings))+u64(0xc1640000)
    out += b'\0'*(8*len(names))+headers+strings
    def align():
        if version == 24: out.extend(b'\0'*(-len(out)%16))
    align()
    counts = [0, 2, 0, 0, 0, 0, 0, 0, 0, 2, 0]
    out += u32(0x12345679)+b''.join(u32(n) for n in counts)+u32(0)
    for block in [4,0,1,2,3,5,6,7,8,9,10]:
        align()
        if block == 1: out += u32(7)+u32(4)
        if block == 9: out += u32(5)+u32(3)+u32(6)+u32(11)
    out += u32(0x87654321)+u32(1)
    asset_start = len(out)
    out += b''.join(u32(n) for n in [0,1,2,3,4])
    out += u32(0)+u32(0x80000002)+u32(0)+u32(0)+u32(0x80000200)
    out += u64(0)+u32(0)
    return bytes(out), asset_start

def pak(data, version=3, compressed=False):
    body, entries = bytearray(), []
    for name, payload in [('AssetRegistry.bin',data), ('Content/Mods/Hyphen-Folder/DA_Item-Hyphen.uasset',b'synthetic-export')]:
        offset = len(body)
        use_zlib = compressed and name == 'AssetRegistry.bin'
        stored = zlib.compress(payload) if use_zlib else payload
        header = u64(offset)+u64(len(stored))+u64(len(payload))+u32(1 if use_zlib else 0)+hashlib.sha1(stored).digest()
        if use_zlib:
            first = offset+73
            header += u32(1)+u64(first if version<5 else first-offset)+u64(first+len(stored) if version<5 else first+len(stored)-offset)
        header += b'\0'+u32(len(payload) if use_zlib else 0)
        body += header+stored
        entries.append((name, header))
    mount = fstring('../../../Voyage/')
    if version < 10:
        index = mount+u32(len(entries))+b''.join(fstring(n)+h for n,h in entries)
    else:
        directory = u32(2)+fstring('')+u32(1)+fstring('AssetRegistry.bin')+struct.pack('<i',-1)
        directory += fstring('Content/Mods/Hyphen-Folder/')+u32(1)+fstring('DA_Item-Hyphen.uasset')+struct.pack('<i',-2)
        directory_offset = len(body)
        body += directory
        index = mount+u32(len(entries))+u64(0)+u32(0)+u32(1)
        index += u64(directory_offset)+u64(len(directory))+hashlib.sha1(directory).digest()
        index += u32(0)+u32(len(entries))+b''.join(h for _,h in entries)
    offset = len(body)
    body += index
    footer = u32(0x5a6f12e1)+u32(version)+u64(offset)+u64(len(index))+hashlib.sha1(index).digest()
    if version >= 7: footer = b'\0'*16+b'\0'+footer
    elif version >= 4: footer = b'\0'+footer
    if version >= 8: footer += b''.join(n.ljust(32,b'\0') for n in [b'Zlib',b'Gzip',b'Oodle',b'',b''])
    return bytes(body)+footer

def utoc(version=8):
    directory = fstring('../../../Voyage/Content/Mods/Hyphen-Folder/')
    first_dir = len(directory)+4
    directory += u32(1)+struct.pack('<IIII',0xffffffff,0xffffffff,0xffffffff,0)
    directory += u32(1)+struct.pack('<III',0,0xffffffff,0)
    directory += u32(1)+fstring('DA_Item-Hyphen.uasset')
    header = bytearray(144)
    header[:16] = b'-==--==--==--==-'
    header[16] = version
    struct.pack_into('<9I',header,20,144,1,0,12,0,32,65536,len(directory),1)
    header[80] = 8
    return bytes(header)+b'\0'*22+directory, 144+22+first_dir

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('output',type=Path)
    out = parser.parse_args().output.resolve()
    out.mkdir(parents=True,exist_ok=True)
    fixtures = {'formats': [], 'utoc_formats': [], 'bad_utoc': []}
    for version in [22,24]:
        data, asset = registry(version)
        path = out/f'registry{version}.bin'; path.write_bytes(data)
        fixtures[f'registry{version}'] = path.as_posix()
        if version == 24:
            bad = bytearray(data); struct.pack_into('<I',bad,asset+20,0xffffffff)
            path = out/'registry-bad-tags.bin'; path.write_bytes(bad); fixtures['bad_tags']=path.as_posix()
    data,_ = registry(24)
    for version,compressed in [(3,False),(3,True),(8,False),(11,False)]:
        path=out/f'pak{version}-{compressed}.pak'; path.write_bytes(pak(data,version,compressed)); fixtures['formats'].append(path.as_posix())
    for version in [2,8]:
        path=out/f'index{version}.utoc'; path.write_bytes(utoc(version)[0]); fixtures['utoc_formats'].append(path.as_posix())
    for kind in ['encrypted','future','truncated','cycle','partitioned']:
        raw,first_dir=utoc(); raw=bytearray(raw)
        if kind=='encrypted': raw[80]|=2
        if kind=='future': raw[16]=99
        if kind=='truncated': raw=raw[:145]
        if kind=='cycle': struct.pack_into('<I',raw,first_dir+4,0)
        if kind=='partitioned': struct.pack_into('<I',raw,52,2)
        path=out/f'bad-{kind}.utoc'; path.write_bytes(raw); fixtures['bad_utoc'].append(path.as_posix())
    fixtures['normal']=[]
    for folder,broken in [('a-healthy',False),('z-broken',True),('b-overlap',False)]:
        target=out/folder; target.mkdir(exist_ok=True)
        archive=bytearray(pak(data))
        if broken: archive[60]^=1
        (target/'Synthetic_P.pak').write_bytes(archive)
        (target/'Synthetic_P.utoc').write_bytes(utoc()[0])
        (target/'Synthetic_P.ucas').write_bytes(b'synthetic directory-index fixture; not a cooked package')
        paths=[(target/('Synthetic_P'+ext)).as_posix() for ext in ['.pak','.utoc']]
        fixtures[folder]=paths
    (out/'fixtures.json').write_text(json.dumps(fixtures,indent=2)+'\n',encoding='utf-8')
    print('Generated fully synthetic registry/pak/IoStore fixtures; no game inputs')

if __name__=='__main__': main()
