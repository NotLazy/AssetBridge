# AssetBridge 0.4.1

AssetBridge keeps supported Item and Skill addons discoverable when several
mods replace `AssetRegistry.bin`. This is the **standalone Windows x64 DLL**
edition on `main`. The `ue4ss` branch contains the alternative 0.3.1 edition.
Install one edition at a time.

The DLL intercepts named Windows file-access calls before Unreal discovers
packages, reads each addon's registry or native package headers, and generates
a supplemental Game Feature plugin. Unreal loads that content through its
existing systems. The original addon and vanilla containers are not rewritten.

No UE4SS, launcher, external runtime tool, mapping file, Python or .NET runtime
is required by AssetBridge. Other addons may require UE4SS for their own scripts.
There are no private Unreal function hooks, executable signatures, native object
layouts or per-build usmap dependencies in this edition.

## Install

1. Close the game. If changing editions, move the old
   `ue4ss/Mods/TLCAddonRegistrar` folder out of the game and disable its mods.txt
   entry. Keep UE4SS if other addons require it.
2. Copy the release's `version.dll` beside
   `Voyage/Binaries/Win64/VoyageSteam-Win64-Shipping.exe`.
3. Install addon container sets under `Voyage/Content/Paks/~mods/`, including
   subfolders if wanted. Keep supplied JSON sidecars as optional fallback.
4. Launch normally. AssetBridge creates the reserved `~mods/AssetBridge/` folder.

Another mod's `version.dll` cannot simply be overwritten; proxy chaining is not
implemented. Close the game before changing addons. To uninstall, move **both**
the DLL and generated `~mods/AssetBridge/` folder out of the game, because cached
content can still load after the DLL is removed.

## Features and limits

- Independent per-provider registry discovery, plus registry-free discovery for
  supported native VoyageItem/VoyageSkill exports in readable IoStore packages.
- JSON fallback and supplementation for compatible missing declarations.
- Hyphen support, ownership checking, bounded readers and per-source isolation.
- A generated registry preserving supported selected tags, bundles and flags;
  exact asset lists leave global scan settings and existing rules untouched.
- Hash-verified disk cache, automatic addon-change invalidation, staged output,
  interrupted-generation recovery and concurrent-instance protection.
- File diagnostics, including skipped sources and overlapping replacements.

Duplicate declarations use deterministic provider order, which is not verified
engine package priority. **Property merging is not implemented.** Overlapping
replacements retain normal engine behavior. Custom Blueprint identities,
unsupported compression, encrypted content and other formats may need compatible
metadata fallback or additional reader support. Oodle decoding is intentionally
unsupported; no decoder DLL is downloaded.

Log: `Voyage/Saved/AssetBridge/AssetBridge.log`. A bad individual input is logged
and isolated. A global cache/generation filesystem failure closes startup rather
than loading stale generated output.

See [compatibility and reader formats](docs/COMPATIBILITY.md),
[addon metadata](docs/MODDER_GUIDE.md) and the [changelog](CHANGELOG.md).

## Build and test

Developer requirements: Windows x64, Visual Studio C++ x64 build tools plus a
Windows SDK, PowerShell, and the Rust MSVC toolchain. `rust-toolchain.toml` pins
Rust 1.95.0. Packaging also uses Python 3's standard library. Visual Studio is
discovered automatically with `vswhere`; no personal paths or game files are
needed. The first build can download locked open-source dependencies.

```powershell
./build.ps1
./test.ps1
./package.ps1
```

`package.ps1` builds, runs the public tests, checks the DLL's version, exports
and runtime dependencies, and writes `out/AssetBridge-0.4.1.zip`. All outputs and
test fixtures stay under ignored `out/`. Tests generate synthetic containers and
metadata; the Windows proxy smoke test checks forwarding and concurrent startup.
The generic template is independently regenerated and compared byte-for-byte.
No test launches a game or modifies saves.

Automated tests do not establish construction, dismantling or save/reload
behavior in the current game. Earlier runtime work targeted UE5.8; future engine
format or loading-policy changes can require support. Source publication does
not update the runtime's supported game/content contracts.

## Source layout and license

- `bootstrap/`: Windows proxy, embedded Rust/Lua generator and synthetic tests.
- `common/`: shared package reader, registry codec and authored template builder.
- `Scripts/`: shared data-only Lua helpers.
- `vendor/`, `offline-oodle/`: pinned source, licenses and the offline adapter.
- `tools/`: portable developer build/notice helpers.

AssetBridge-authored source is source-available under the restrictive
AssetBridge Restricted Use and No-Redistribution License. Private use and
modification are allowed; redistribution requires prior written permission. See [LICENSE.txt](LICENSE.txt) and
[third-party provenance](THIRD-PARTY-NOTICES.md). Game binaries, extracted assets,
vanilla registries, mappings and saves are not included. See
[contributing](CONTRIBUTING.md) and [publishing both branches](PUBLISHING.md).

## License

AssetBridge-authored material is covered by `LicenseRef-AssetBridge-Restricted` in
[LICENSE.txt](LICENSE.txt). Private use and modification are permitted;
redistribution requires prior written permission. Third-party components
retain their own licenses. GitHub platform rights and prior valid license
grants are not withdrawn by these terms.
