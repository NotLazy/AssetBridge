# AssetBridge 0.3.1 — UE4SS

AssetBridge keeps supported Item and Skill addons discoverable when several
mods replace `AssetRegistry.bin`. This is the **UE4SS edition** on `ue4ss`.
The `main` branch contains the alternative standalone DLL edition, 0.4.1.
Install one edition at a time.

## Install

1. Close the game and preserve the previous registrar folder as a backup.
2. Install UE4SS separately if it is not already installed.
3. Copy the release's `ue4ss/Mods/TLCAddonRegistrar` folder into the existing
   installation. Keep `enabled.txt`; if using `mods.txt`, enable
   `TLCAddonRegistrar : 1`.
4. Install addon container sets under `Voyage/Content/Paks/~mods/`, including
   subfolders, then launch normally. No launcher or external compatibility
   program is needed.

When changing from the standalone edition, move its `version.dll` and generated
`~mods/AssetBridge/` folder out of the game first. Cached generated content can
still load after that DLL is removed. Keep other addons' UE4SS files.

## Behavior

- Read each provider's supported registry independently and verify package
  ownership, avoiding accidental registration of unrelated copied vanilla rows.
- Discover supported native VoyageItem/VoyageSkill exports directly from readable
  IoStore headers, without a registry or JSON declaration.
- Supplement incomplete metadata with headers and optional schema-1 JSON.
- Accept hyphens in supported asset object, package and directory names.
- Isolate malformed sources and providers; log reasons and continue healthy mods.
- Validate loaded classes, paths and primary identities before registration.
  Register missing assets and recognize already-correct registrations.
- Retain earlier valid declarations when a later provider fails preflight.
- Cache automatic discovery in memory for the Lua session. Registrations remain
  idempotent when initialization runs again.

The native registrar checks its required engine capabilities. Missing global
capabilities disable registration with a diagnostic. A malformed individual
source does not permanently latch the entire registrar into a failed state.
The vanilla diagnostic is read-only; its failure does not block isolated checks
of healthy providers.

Logs are written to UE4SS's log and
`ue4ss/Mods/TLCAddonRegistrar/dlls/registrar.log`.

**Property merging is not implemented.** Duplicate metadata uses normalized
provider order, which has not been verified as engine mount priority. Occupied
runtime primary IDs can cause a provider to be skipped. Actual replacements
retain normal engine behavior. Registration does not automatically purchase
skills or unlock recipes. See [compatibility](docs/COMPATIBILITY.md) and
[addon metadata](docs/MODDER_GUIDE.md) for supported formats and limitations.

## Build and test

Developer requirements: Windows x64, Git, Python 3, the pinned Rust MSVC toolchain,
and Visual Studio C++ x64 build tools with a Windows SDK. No game installation,
mapping file, private Unreal checkout or private UE4SS submodule is required.
Visual Studio is discovered automatically. Rust is pinned in `rust-toolchain.toml`.

```powershell
./build.ps1
./test.ps1
./package.ps1
```

The first build fetches pinned public UE4SS headers, fmt and an official UE4SS
development DLL used only to construct the import library. Downloaded inputs
stay under ignored `out/sdk`; the SDK DLL is neither executed nor distributed
in the mod ZIP. Archive, DLL and source-commit checks reject dependency drift.
The reviewed build SDK is experimental UE4SS 3.0.1-1142. UE4SS 4.x runtime ABI
compatibility has not been established by these source-publication checks.

The package command runs public synthetic tests, then writes
`out/AssetBridge_UE4SS-0.3.1.zip`. Tests cover the actual binary codecs, generated
fixtures, mock registration behavior, native capability safety and Rust reader.
The authored generic template is independently reproduced. No default test
reads or launches the game. Automated tests do not establish current-game
construction, dismantling or save/reload behavior.

See [developer instructions](docs/BUILDING.md) for an existing SDK cache, offline
operation and an optional read-only executable check. Checked-in capability
tables are sufficient for normal builds. Regeneration is an advanced maintainer
operation requiring the reviewed baseline executable and the optional Python
packages in `requirements-maintainer.txt`; no executable is supplied here.
Future game builds can require updated native capability support.

## Source layout and license

- `bridge.cpp`, capability headers and `Scripts/`: UE4SS registrar and Lua policy.
- `package-reader/`: statically linked shared Rust reader and C boundary.
- `common/`: shared reader/codec source and reproducible authored template.
- `vendor/`, `offline-oodle/`: pinned source, licenses and offline adapter.
- `tests/`, `tools/`: synthetic fixtures and portable developer workflows.

AssetBridge-authored source is source-available under the restrictive
AssetBridge Restricted Use and No-Redistribution License. Private use and
modification are allowed; redistribution requires prior written permission. See [LICENSE.txt](LICENSE.txt),
[third-party provenance](THIRD-PARTY-NOTICES.md), [changelog](CHANGELOG.md),
[contributing](CONTRIBUTING.md) and [publishing both branches](PUBLISHING.md).
Game binaries, extracted assets, vanilla registries, mappings and saves are not
included. Source publication retains the runtime version; it does not establish
compatibility with a newer game build.

## License

AssetBridge-authored material is covered by `LicenseRef-AssetBridge-Restricted` in
[LICENSE.txt](LICENSE.txt). Private use and modification are permitted;
redistribution requires prior written permission. Third-party components
retain their own licenses. GitHub platform rights and prior valid license
grants are not withdrawn by these terms.
