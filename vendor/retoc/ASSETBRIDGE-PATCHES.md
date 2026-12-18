# Pinned retoc reader/writer

Upstream: https://github.com/trumank/retoc
Commit: `885a8dae740cb1ce1e41ff2e74f67f9f0c118237`
License: MIT; upstream copyright and license are preserved in LICENSE.

Only the library, source and workspace dependency declarations are included.
The command-line application, tests/fixtures, Git metadata and build outputs
are excluded. AssetBridge does not run a separate retoc executable.

Local changes:

- Generic untrusted arrays: at most 1,000,000 elements and 64 MiB of element
  storage. Read each element before a fallible incremental reservation.
- Byte buffers and strings: at most 64 MiB, with fallible allocation.
- Reject invalid UTF-8/UTF-16 and impossible signed string lengths with errors.
- Name batches and export bundle counts are checked before allocation.
- IoStore chunk/decompression buffers are bounded to 64 MiB.
- Validate directory/file links, chunk references, depth and cycles before
  recursively enumerating paths.

Both AssetBridge hosts additionally patch oodle_loader to the offline adapter.
No decoder download or external decoder DLL load is permitted.

These are practical parser resource limits and malformed-input rejection;
they do not promise that an in-process component can survive arbitrary system
resource exhaustion or that every upstream code path has received a complete
security audit.
