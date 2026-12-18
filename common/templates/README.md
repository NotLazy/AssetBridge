# Authored native feature template

`feature.zen` is a 505-byte empty native `GameFeatureData` object used as the
framework's package-layout seed and as an authored synthetic test fixture.
It has no game property values, Blueprint code, textures, meshes or game GUIDs.
Its imports are generic CoreUObject/GameFeatures types and its package name is
AssetBridge's own `/AssetBridgeRuntime/AssetBridgeRuntime`.

The reproducible source is `common/template_generator.rs`. It constructs a new
default retoc header from explicit constants and computed native import hashes,
then writes an empty tagged object and the standard package end marker. It does
not read a game, a mapping, the existing template, or a private authoring tool.
Its `--check` argument reads the comparison target only after constructing the
bytes independently.

On `main`, verify reproduction with:

```powershell
cargo run --locked --release --manifest-path bootstrap/Cargo.toml --bin template-generator -- --check common/templates/feature.zen
```

On `ue4ss`, use `package-reader/Cargo.toml` instead. To generate another file,
replace `--check common/templates/feature.zen` with an output path under `out/`.
The public test entry points include this reproduction check.

Expected SHA-256:

`3b9c7b8504551227e5b187ab351e045db2041f412db113e9b639851a5098bc81`

`feature.json` is a retained generic declarative description from the earlier
authoring pipeline. It contains no export property values; its obsolete file
offset fields are not the source of truth and are not used by the constructor.
The historical private preparation script is intentionally not required or
included. Preserve this provenance without describing its historical scaffold
as a clean-room origin. The current binary is independently reproducible from
the generic source above.
