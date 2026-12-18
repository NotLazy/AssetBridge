"""Collect pinned dependency license texts without embedding machine-local paths."""
import argparse
import json
from pathlib import Path
import subprocess

ROOT = Path(__file__).resolve().parents[1]

def license_files(folder, recursive=False):
    paths = folder.rglob('*') if recursive else folder.iterdir()
    return sorted(p for p in paths if p.is_file() and p.stat().st_size < 200000
                  and p.name.lower().startswith(('license', 'copying', 'copyright', 'notice')))

def generate(manifest, output, sdk_root=None):
    raw = subprocess.check_output(['cargo', 'metadata', '--locked', '--format-version', '1',
                                   '--manifest-path', str(manifest)], cwd=str(manifest.parent), text=True, encoding='utf-8')
    metadata = json.loads(raw)
    sections = ['AssetBridge third-party notices\n\nThis list includes resolved build dependencies; '
                'not every dependency is linked into the runtime DLL. Source licenses are retained in the repository.\n']
    for package in sorted(metadata['packages'], key=lambda p: (p['name'], p['version'])):
        if package['name'].startswith('assetbridge-'):
            continue
        folder = Path(package['manifest_path']).parent
        sections.append('\n=== {name} {version} ===\nLicense: {license}\nUpstream: {upstream}\n'.format(
            name=package['name'], version=package['version'], license=package.get('license') or 'See source license',
            upstream=package.get('repository') or package.get('source') or 'Local AssetBridge source'))
        paths = license_files(folder, recursive=True)
        if not paths:
            paths = license_files(folder.parent)
        if package['name'] == 'lua-src':
            paths.extend(folder.glob('lua-*/lua.h'))
        for path in sorted(set(paths)):
            try:
                label = path.relative_to(folder).as_posix()
            except ValueError:
                label = path.name
            sections.append('\n' + label + '\n' + path.read_text(encoding='utf-8', errors='replace'))
    for title, path in [('rxi/json.lua', ROOT/'Scripts/json.LICENSE'),
                        ('miniz source', ROOT/'vendor/miniz/LICENSE'),
                        ('retoc vendored source', ROOT/'vendor/retoc/LICENSE')]:
        sections.append('\n=== ' + title + ' ===\n' + path.read_text(encoding='utf-8'))
    if sdk_root:
        sdk_root = sdk_root.resolve()
        candidates = []
        for name in ('source', 'fmt'):
            folder = sdk_root/name
            if folder.is_dir():
                candidates.extend(license_files(folder, recursive=True))
        for path in sorted(set(candidates)):
            sections.append('\n=== UE4SS build SDK / ' + path.relative_to(sdk_root).as_posix() + ' ===\n'
                            + path.read_text(encoding='utf-8', errors='replace'))
    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_text('\n'.join(sections), encoding='utf-8')
    print('Wrote dependency notices: ' + str(output))

if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--manifest', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--sdk-root', type=Path)
    args = parser.parse_args()
    generate(args.manifest.resolve(), args.output.resolve(), args.sdk_root)
