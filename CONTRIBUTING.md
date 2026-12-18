# Contributing

AssetBridge has two maintained branches:

- `main`: standalone Windows DLL edition, currently 0.4.1.
- `ue4ss`: UE4SS edition, currently 0.3.1.

Target changes to the affected edition. Shared readers live in `common/`, Lua
binary helpers in `Scripts/`, and pinned third-party source in `vendor/`.
Apply and test shared fixes on both branches; do not merge edition-specific
entry points or packaging scripts wholesale between branches.

Run `./build.ps1`, `./test.ps1` and `./package.ps1` on Windows before proposing a
release. The default tests use synthetic inputs and mocked engine calls. They do
not require a game installation and are not evidence of successful gameplay.
Document any manual game checks separately, including game and engine versions.

Preserve bounded reads, per-provider error isolation, metadata ownership checks,
offline runtime behavior and the matching dependency lockfile. No mod-supplied
Lua is evaluated during discovery. Do not add a runtime decoder downloader.

Never commit game executables, extracted game assets, complete vanilla
registries, mappings, saves, credentials or local build products. Runtime cache
files and downloaded SDK inputs belong under ignored directories. The tiny
authored generic template under `common/templates` is the explicit source input
described in its provenance file.

Changes to vendored libraries must retain upstream licenses and update
`vendor/retoc/ASSETBRIDGE-PATCHES.md` or the relevant provenance manifest.
Keep supported formats and limitations accurate. Registration compatibility
does not imply property, Blueprint or gameplay merging.

## License for contributions

AssetBridge-authored material is source-available under the restricted
[project license](LICENSE.txt), not a general open-source redistribution
grant. Private modifications and submissions to the official project are
permitted under its contribution clause. Keep third-party licenses intact.
