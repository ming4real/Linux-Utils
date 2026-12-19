# Changelog

## 0.2.1

- Use one boundary-pruned native `du` traversal per selected filesystem
  view where supported. Preserve the BusyBox-compatible fallback and separate
  file discovery from native directory totals.
- Reuse inclusive totals across the report, distinguish exclusive attribution
  and conditional recovery, and show why incomplete measurements ended.
- Group shared Yocto caches by role and path, retain build associations and
  provide conservative build review ceilings.
- Show manager-reported Docker reclaimable space separately in the summary.
  Fall back to the standard Docker table when needed and skip unrelated
  manager queries on focused audits.

## 0.2.0

- Separate inode-block accounting from bounded file discovery. Roll up
  disjoint child scopes and mark partial measurements and reconciliation
  coverage explicitly.
- Report numerical conditional recovery for eligible APT archives and
  indexes, with size confidence and removal conditions.
- Add local Docker and containerd evidence, consolidate merged overlay
  views, and identify container logs, rotation settings and crash files.
- Discover and measure multiple configured builds and shared caches.
  Add versioned kernel groups, focused package filtering and read-only
  ext reserve evidence.
- Add concise text sections and version 2 of the JSON schema.

## 0.1.0

- Add a standalone read-only audit for local Linux filesystem views, files,
  inode pressure, deleted-open allocations and cleanup candidates.
- Add Debian package evidence and simulation, OpenEmbedded update and storage
  context, and optional inspection of existing Yocto build and cache paths.
- Provide private text or JSON report files and scratch-free stdout output.
- Add fixture tests for shell portability, scan boundaries, resource
  attribution and collection limitations.
