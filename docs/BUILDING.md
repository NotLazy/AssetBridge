# Building the UE4SS edition

Build from the repository's UE4SS branch on Windows x64. Install Git, Python 3,
the repository-pinned Rust MSVC toolchain, and Visual Studio 2022 or Build Tools
with **Desktop development with C++** and a Windows SDK. Run the commands from
64-bit PowerShell. The scripts locate Visual Studio with `vswhere`; no particular
installation drive, edition, username or game installation is assumed.

```powershell
./build.ps1
./test.ps1
./package.ps1
```

`build.ps1` builds `out/ue4ss/release/main.dll`. `test.ps1` builds first and runs
synthetic parser, mock registration, native capability and Rust reader tests.
`package.ps1` builds and tests, then writes
`out/AssetBridge_UE4SS-0.3.1.zip`. It preserves an existing archive under
`out/archive` instead of deleting it. No default test reads or executes the game.

An optional read-only check against an explicitly supplied executable is:

```powershell
./test.ps1 -GameExecutable 'D:/Games/Voyage/Voyage/Binaries/Win64/VoyageSteam-Win64-Shipping.exe'
```

On the first build, `tools/bootstrap-ue4ss-sdk.ps1` fetches the public UE4SS
source commit and fmt commit recorded in `tools/ue4ss-sdk.lock.json`. It downloads
one pinned official UE4SS development archive, checks the archive and DLL SHA-256
values, and extracts only `ue4ss/UE4SS.dll`. The DLL is read to prepare the import
library; it is not executed or included in AssetBridge's release ZIP. Only public
tracked headers are used. The private `UEPseudo` Unreal submodule and other
recursive submodules are neither fetched nor required. An Epic account, Unreal
source checkout and private game files are not required to build or test.

The default SDK cache is `out/sdk`. An existing cache can be selected explicitly:

```powershell
./build.ps1 -SdkRoot 'D:/BuildCaches/AssetBridge-sdk'
./test.ps1 -SdkRoot 'D:/BuildCaches/AssetBridge-sdk' -Offline
```

Offline operation requires both the pinned SDK cache and Cargo dependencies to
have been fetched already. Hash or source-commit mismatches fail the build rather
than silently selecting a different SDK. These are build dependency pins, not
game-executable allowlists or maximum supported UE4SS runtime versions. Runtime
compatibility still depends on the capabilities AssetBridge checks.

All source dependencies retain their upstream licenses. The SDK and fmt use MIT
licenses; the packaged notices include applicable SDK, Lua, miniz and Rust
dependency notices. Do not add downloaded SDK DLLs, game assets, mappings, game
executables or machine-specific `out` contents to the source repository.

Synthetic registries deliberately use zero name hashes because the registry
reader does not consume those hashes. The synthetic pak and IoStore inventory
fixtures are parser inputs, not game content for mounting in Unreal. They verify
supported formats and rejection behavior without proprietary samples. Automated
tests do not establish gameplay compatibility or guarantee future engine builds.
