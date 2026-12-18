# AssetBridge source and third-party notices

Source provenance for both branches. Full upstream license texts are preserved
in the files listed below.

## AssetBridge framework

License: **AssetBridge Restricted Use and No-Redistribution License 1.0**.

Existing project notice:

> Copyright (c) 2026 TLC addon project contributors

The repository's project license applies to AssetBridge-authored source,
scripts, documentation and generated framework metadata. Third-party code
retains the copyrights and licenses below. No personal copyright owner has
been inferred or substituted for the existing project notice.

The native GameFeatureData stub is generated framework metadata. Its contents
are an empty native GameFeatureData object, generic engine class/import names,
AssetBridge's own object/package name and format/version/layout metadata.
The accompanying `common/template_generator.rs` constructs its 505 bytes from those
definitions without a game asset, mappings file, existing template or private
authoring tool as input. The original template SHA-256 is:

`3b9c7b8504551227e5b187ab351e045db2041f412db113e9b639851a5098bc81`

Game names, engine names and class names identify interoperability targets;
this project does not claim ownership of their names, trademarks or original
game/engine assets. Original game executables, registries, mappings, textures,
Blueprints, meshes, saves and mod payloads are not part of this source repository.

## Vendored retoc library

- Upstream: <https://github.com/trumank/retoc>
- Library version: **0.1.5**.
- Pinned upstream commit: **885a8dae740cb1ce1e41ff2e74f67f9f0c118237**.
- License: **MIT**.
- Copyright: **2025 Truman Kilen and Archengius**.
- Included source: `vendor/retoc/Cargo.toml`, `vendor/retoc/retoc/Cargo.toml`,
  `vendor/retoc/retoc/src/*.rs` and `vendor/retoc/LICENSE`.
- Local changes and resource limits are described in
  `vendor/retoc/ASSETBRIDGE-PATCHES.md`. Sources have also been formatted.
- The upstream CLI, fixtures, Git database and build outputs are not included.

The complete upstream MIT license is preserved at `vendor/retoc/LICENSE`.
The project's `offline-oodle` crate is an AssetBridge-authored error-only adapter;
it is not a copy of a proprietary Oodle decoder and contains no downloader.

## Vendored miniz decompressor and headers

- Upstream: <https://github.com/richgel999/miniz>
- Pinned tag: **3.0.2**.
- Resolved tag commit: **293d4db1b7d0ffee9756d035b9ac6f7431ef8492**.
- License used for the vendored decompressor: **MIT**.
- Copyright notices preserved from upstream:
  **2013–2014 RAD Game Tools and Valve Software**;
  **2010–2014 Rich Geldreich and Tenacious Software LLC**.
- Included upstream files: `miniz_tinfl.c`, `miniz_tinfl.h`, `miniz_common.h`,
  `miniz.h`, `miniz_tdef.h`, `miniz_zip.h` and `LICENSE`, under `vendor/miniz/`.
- Their exact SHA-256 values are recorded in `vendor/miniz/source.json`.
- `miniz_export.h` is a small local build shim defining `MINIZ_EXPORT`; it is
  not listed as an unchanged upstream file in that hash manifest.

The complete upstream license is preserved at `vendor/miniz/LICENSE` and the
source file's embedded notice. An older public-domain description in a header
does not justify removing the preserved decompressor's MIT notices.

## Vendored rxi json.lua

- Upstream: <https://github.com/rxi/json.lua>
- Pinned commit: **dbf4b2dd2eb7c23be2773c89eb059dadd6436f94**.
- Reported module version: **0.1.2**.
- License: **MIT**.
- Copyright: **2020 rxi**.
- Included files: `Scripts/json.lua` and `Scripts/json.LICENSE`.
- The pin is recorded in `Scripts/json-source-commit.txt`.

The complete license is retained both in `Scripts/json.lua` and in
`Scripts/json.LICENSE`. This audit compared the source against the pinned
upstream commit and found it identical after line-ending normalization.

## Dependencies obtained during builds

Rust dependencies are resolved by the committed `Cargo.lock` for each frontend.
Their sources are fetched from the declared public registries/repositories;
they are not relicensed by the AssetBridge project license. A generated binary release
must include its applicable dependency notices and complete license texts.

`tools/third_party_notices.py` collects dependency notices from the selected
locked Cargo graph during packaging. SDK build-input license texts are also
collected for the UE4SS edition. Build outputs are ignored by Git.

Pinned Git dependencies in the inspected retoc graph:

| Dependency | Version | Commit | Declared license |
| --- | --- | --- | --- |
| repak | 0.2.2 | 71d06644746134bd59ed1467bae1856704d2f8bb | MIT OR Apache-2.0 |
| jmap | 0.1.0 | 3ba766e3f2b3035f8c4334ed9598e41122823746 | MIT |
| ser-hex | 0.1.0 | 3d890bb069929e9c9c4c817c433f9b8753c264ed | MIT OR Apache-2.0 |

The Oodle loader Git dependency is replaced by AssetBridge's local offline
adapter in both frontend manifests. No Oodle implementation or decoder binary
is supplied by this repository.

The standalone runtime additionally embeds Lua through `mlua` / `lua-src`.
Retain the exact Lua and crate license texts produced from the selected lockfile
when distributing binaries. Do not assume the AssetBridge project license text alone covers all
linked dependencies.

## UE4SS build interface

The UE4SS frontend uses public UE4SS headers and runtime exports. The inspected
source pin is **8f7b2ca3c259df527c743a1568c400b61a1475cf** of
<https://github.com/UE4SS-RE/RE-UE4SS>. Its root license is MIT with the notice:
**Copyright (c) 2022 Narknon**. Public SDK components can carry their own notices.

UE4SS itself and its downloaded SDK/build files should remain external build
inputs unless the relevant source and notices are deliberately vendored.
The standalone DLL does not require UE4SS at runtime.

## Compatibility fingerprints

The UE4SS frontend's capability tables contain selected masked instruction
fingerprints and addresses derived from analysis of a local game executable.
They are compatibility metadata; the original executable is not redistributed.
The project license does not grant rights to the original game or engine code.
Regenerating those tables requires the developer's own reviewed baseline copy.
Do not include a game executable or extracted game registry as a test fixture.
