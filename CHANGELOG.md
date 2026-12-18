# Changelog — UE4SS edition

## 0.3.1

- Accept hyphens in supported asset object and directory names.
- Isolate bad providers and failed preflights, continuing healthy addons.
- Remove the permanent global failure latch; later initialization can retry
  transient failures. A replaced vanilla diagnostic no longer aborts all mods.
- Discover supported native Item/Skill exports directly from package headers.
- Allow headers and JSON to supplement incomplete registry metadata.
- Resolve duplicate declarations deterministically after successful preflight,
  retaining earlier candidates when later providers are invalid.
- Add native file logging and bounded malformed-reader rejection.
- Accept a narrowly reviewed compiler TLS-offset variation without relaxing
  instruction or object-layout checks.

No property merger or automatic usmap generator is included. Metadata order is
not verified engine mount order; ordinary replacement priority remains in effect.

## 0.3.0

- Automatic per-provider registry/container discovery for supported Item/Skill
  assets, with embedded binary readers and optional JSON fallback.
- Native engine capability discovery and additive primary registration under UE4SS.

## Source publication

Source is now arranged as a standalone repository with two edition branches,
portable public SDK bootstrap, synthetic default tests, license provenance and
an independently reproducible template. Publication cleanup retains version
0.3.1 and does not establish current-game gameplay compatibility.
