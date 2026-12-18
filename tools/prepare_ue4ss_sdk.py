"""Prepare pinned public headers and import data without private Unreal headers.

The PE reader uses Python's standard library and never loads or executes the DLL.
Only a DLL with the pinned SHA-256 is accepted.
"""
from __future__ import annotations
import argparse
import hashlib
import json
from pathlib import Path
import struct
import subprocess


def public_exports(path: Path) -> list[str]:
    data = path.read_bytes()
    def at(fmt: str, offset: int):
        size = struct.calcsize(fmt)
        if offset < 0 or offset + size > len(data):
            raise ValueError('Truncated PE input')
        return struct.unpack_from(fmt, data, offset)
    if data[:2] != b'MZ':
        raise ValueError('Expected a PE DOS header')
    pe, = at('<I', 0x3c)
    if data[pe:pe+4] != b'PE\0\0':
        raise ValueError('Expected a PE signature')
    machine, count = at('<HH', pe+4)
    optional_size, = at('<H', pe+20)
    optional = pe+24
    if machine != 0x8664 or at('<H', optional)[0] != 0x20b:
        raise ValueError('Expected a Windows x64 PE32+ DLL')
    sections = []
    for index in range(count):
        section = optional+optional_size+40*index
        virtual_size, virtual, raw_size, raw = at('<IIII', section+8)
        sections.append((virtual, max(virtual_size, raw_size), raw, raw_size))
    def offset(rva: int, size: int = 1) -> int:
        for virtual, span, raw, raw_size in sections:
            delta = rva-virtual
            if 0 <= delta and delta+size <= span and delta+size <= raw_size:
                result = raw+delta
                if result+size <= len(data):
                    return result
        raise ValueError('PE export RVA is outside file data')
    export_rva, export_size = at('<II', optional+112)
    if export_size < 40:
        raise ValueError('DLL does not expose a PE export directory')
    export = offset(export_rva, 40)
    names_count, = at('<I', export+24)
    names_rva, = at('<I', export+32)
    if not 1 <= names_count <= 100_000:
        raise ValueError('Invalid PE export name count')
    names_table = offset(names_rva, names_count*4)
    names = []
    for index in range(names_count):
        name_rva, = at('<I', names_table+index*4)
        start = offset(name_rva)
        end = data.find(b'\0', start, min(len(data), start+65536))
        if end < 0:
            raise ValueError('Unterminated PE export name')
        name = data[start:end].decode('ascii')
        if not name or any(c.isspace() for c in name):
            raise ValueError('Invalid PE export name')
        names.append(name)
    return sorted(set(names))


def verify_commit(path: Path, expected: str):
    actual = subprocess.check_output(['git', '-C', str(path), 'rev-parse', 'HEAD'], text=True).strip()
    if actual != expected:
        raise ValueError(f'Pinned SDK commit differs in {path.name}')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--repository-root', required=True, type=Path)
    parser.add_argument('--sdk-root', required=True, type=Path)
    parser.add_argument('--dll-path', required=True, type=Path)
    parser.add_argument('--out-dir', required=True, type=Path)
    parser.add_argument('--rust-library', required=True, type=Path)
    args = parser.parse_args()
    repo, sdk, out = args.repository_root.resolve(), args.sdk_root.resolve(), args.out_dir.resolve()
    lock = json.loads((repo/'tools/ue4ss-sdk.lock.json').read_text(encoding='utf-8'))
    source, fmt = sdk/'source', sdk/'fmt'
    verify_commit(source, lock['source_commit'])
    verify_commit(fmt, lock['fmt_commit'])
    if hashlib.sha256(args.dll_path.read_bytes()).hexdigest() != lock['dll_sha256']:
        raise ValueError('Pinned public UE4SS DLL SHA-256 differs')
    names = public_exports(args.dll_path)
    if '?IsInGameThread@Unreal@RC@@YA_NXZ' not in names:
        raise ValueError('Pinned UE4SS DLL is missing the game-thread capability')
    out.mkdir(parents=True, exist_ok=True)
    original = source/'UE4SS/include/GUI/GUITab.hpp'
    header = original.read_text(encoding='utf-8')
    if header.count('#include <GUI/GUI.hpp>') != 1:
        raise ValueError('Expected public GUITab header include is absent or ambiguous')
    shadow = out/'include/GUI/GUITab.hpp'
    shadow.parent.mkdir(parents=True, exist_ok=True)
    shadow.write_text(header.replace('#include <GUI/GUI.hpp>', '// GUI.hpp omitted: no declarations here require it.'), encoding='utf-8')
    (out/'UE4SS.def').write_text('LIBRARY UE4SS.dll\nEXPORTS\n'+''.join(f'  {name}\n' for name in names), encoding='ascii')
    includes = [out/'include', source/'UE4SS/include', fmt/'include']
    includes.extend(p for p in sorted((source/'deps/first').glob('*/include')) if p.parent.name != 'Unreal')
    options = ['/nologo', '/LD', '/MD', '/O2', '/Zi', '/EHsc', '/std:c++20', '/utf-8', '/W4', '/D_ITERATOR_DEBUG_LEVEL=0']
    options += [f'/I"{path}"' for path in includes]
    options += [f'"{repo / "bridge.cpp"}"', f'/Fo"{out / "bridge.obj"}"', f'/Fd"{out / "compile.pdb"}"',
                '/link', f'"{out / "UE4SS.lib"}"', f'"{out / "miniz_tinfl.obj"}"', 'bcrypt.lib',
                f'"{args.rust_library.resolve()}"', f'"{out / "main.res"}"',
                'ntdll.lib', 'userenv.lib', 'ws2_32.lib', 'crypt32.lib', 'secur32.lib', 'shell32.lib', 'ole32.lib',
                f'/OUT:"{out / "main.dll"}"', f'/PDB:"{out / "main.pdb"}"', f'/IMPLIB:"{out / "main.lib"}"']
    (out/'compile.rsp').write_text(' '.join(options)+'\n', encoding='utf-8')
    print(f'Prepared pinned public headers and {len(names)} import symbols; no private Unreal source used')


if __name__ == '__main__':
    main()
