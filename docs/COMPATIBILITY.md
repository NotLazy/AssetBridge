# Compatibility scope

AssetBridge restores supported Item and Skill registrations when independently
packaged mods ship competing asset registries. It does not combine modifications
to the values of the same asset.

Discovery sources, in order of available metadata:

1. Each provider's own supported `AssetRegistry.bin`.
2. Supported native `VoyageItem` / `VoyageSkill` exports in readable IoStore
   headers, including assets absent from the provider's registry.
3. Compatible schema-1 `.tlcaddon.json` declarations for remaining assets.

Copied registry entries are selected only when that provider actually supplies
the package. Header discovery does not infer custom Blueprint primary identities.
Paths are canonical top-level ASCII `/Game/` object paths with matching
`Item:ObjectName` or `Skill:ObjectName` IDs; hyphens are supported.

## Reader support

| Input | Supported scope |
| --- | --- |
| Registry | Cooked, editor-filtered versions 22 and 24 |
| Pak metadata | Versions 3–8, 10 and 11; both v8 layouts; full directory index required for v10/11 |
| Registry payload compression | Uncompressed and zlib, with SHA1 validation |
| IoStore inventory | Indexed, unencrypted versions 2–8; one partition, matching UCAS |
| Package discovery | Supported readable Zen headers; native Item/Skill identities |

Unknown versions, missing indexes, encrypted data and unsupported compression
are logged and left eligible for compatible metadata fallback. The offline Oodle
adapter deliberately returns an unsupported error. It never downloads or loads a
decoder DLL. Practical allocation, read and traversal limits are documented in
the source and vendored patch notes; this is not an exhaustive security audit.

Duplicate metadata declarations use deterministic normalized provider order.
That order has not been established as Unreal's actual mounted package priority.
Ordinary engine replacement priority still determines the loaded object.
Overlapping package diagnostics say `MERGE SKIPPED`; no property merger is shipped.

The standalone DLL's generated feature uses exact asset lists and does not
broaden global scan settings. The UE4SS edition validates actual loaded objects
and may skip a provider whose primary identity is already occupied by a different
object path. Registration does not automatically purchase skills or unlock
recipes. Addon gameplay scripts may still require UE4SS independently.

## Verification boundary

Public tests generate synthetic registry/container inputs and mock game calls;
the Windows proxy and C++/Rust boundary have separate host-side smoke checks.
No test fixture contains an extracted game asset or vanilla registry. These tests
cannot establish current-game construction, dismantling or save/reload behavior.
Record those acceptance checks against the exact game build separately.

Neither edition guarantees every future game or engine build. Engine formats,
loading policy or, for the UE4SS edition, required native capabilities can change.
