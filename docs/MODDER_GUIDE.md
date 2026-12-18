# Addon metadata

Install addon containers under `Voyage/Content/Paks/~mods/`, including subfolders.
Keep matching `.pak`, `.utoc` and `.ucas` basenames together. Restart the game
after adding, changing or removing addons.

Use unique stable package paths and primary IDs. Include accurate Item/Skill
records in the provider's own registry when possible. Direct native Item/Skill
exports can instead be discovered from supported IoStore headers, without a
registry or JSON. Explicit compatible metadata is still needed where the class
or primary identity cannot be safely inferred.

An optional sidecar supplements missing declarations:

```json
{
  "schema": 1,
  "addon": "YourAuthor.YourAddon",
  "container": "YourAddon_P",
  "assets": [
    {
      "type": "Item",
      "id": "Item:DA_Item_YourModule",
      "path": "/Game/Mods/YourAddon/DA_Item_YourModule.DA_Item_YourModule"
    }
  ]
}
```

Save it as `YourAddon_P.tlcaddon.json` beside the matching container set. A
manifest is limited to 64 KiB and 256 records. Paths, names and identities must
agree. A malformed manifest contributes no partial list. `game_sha256`, when
present in the UE4SS edition's manifest, is informational provenance rather than
a game-build allowlist.

JSON provides identity/class declarations, not arbitrary asset tags or bundles.
The standalone edition preserves supported selected registry tags and bundles
when readable registry records are available. Neither edition authors missing
items or recipes, repairs stale cooked content, or merges replacement properties.

Test normal skill purchase, crafting, construction, dismantling, save/reload and
coexistence with other addons. A successful registration log is not a complete
gameplay acceptance test.
