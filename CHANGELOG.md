# Changelog — standalone DLL edition

## 0.4.1

- Accept hyphens in supported asset object and directory names.
- Isolate bad discovery sources, unreadable inputs and oversized providers while
  continuing healthy addons. Reject malformed manifests without partial records.
- Discover supported native Item/Skill assets directly from readable package
  headers, without requiring registry or JSON metadata.
- Let headers and JSON supplement incomplete registry metadata.
- Resolve duplicate metadata deterministically and log the selected provider.
- Preserve actionable skip/conflict diagnostics when reusing generated cache.
- Bound malformed reader allocations and reject invalid directory graphs.

No property merger or automatic usmap generator is included. Metadata order is
not verified engine mount order; normal replacement priority remains in effect.

## 0.4.0

- Introduce the standalone Windows version.dll bootstrap.
- Embed registry/container discovery and generation without UE4SS or a launcher.
- Generate a supplemental native Game Feature plugin with exact asset lists.
- Add fingerprinted persistent cache, output integrity checks and staged output.

## Source publication

Source is now arranged as a standalone repository with `main` and `ue4ss`
branches, portable Windows build scripts, synthetic public tests, license
provenance and a reproducible authored template. Publication cleanup retains
the 0.4.1 runtime version. It does not establish support for a newer game build.
