# Changelog

## 0.4.1

- Fix AWK escape warnings in project and layer collectors.
- Consolidate layer and Git checkout aliases and preserve their discovery
  sources in the structured evidence and report.
- Check Wrynose tool minima and report documented host distribution support
  separately from tools on the current PATH.
- Report empty, missing, unresolved and inaccessible configured artifact
  search locations. Keep the existing discovery scope.
- Extend the build-host, schema and artifact regression tests and replay saved
  Project Mac evidence.

## 0.4.0

- Report inherited process limits while retaining output caps. Summarise host
  hardware, pressure, tools, virtualisation and storage from saved evidence.
- Inspect local kas configurations and Git checkouts with optional PyYAML.
  Document existing BitBake settings, layers, deploy artifacts and available
  build-to-image identifiers. Check available host tool versions for Kirkstone
  and Scarthgap.
- Provide Markdown and JSON comparisons. Report changes in collection
  privileges, profile, schema and coverage alongside system evidence.
- Use the repository’s `inventory.DATE.HOSTNAME` naming convention.

## 0.3.1

- Write inventories to `./results/` by default. Use collision-safe UTC and
  hostname basenames for directories and archives, with `anonymous` in
  sanitised runs.
- Detect denied LVM queries, including exit-zero reports. Retain usable rows
  and the existing read-only device-mapper and sysfs evidence.
- Distinguish complete DTS output with warnings from failure, incomplete output
  and truncation. Preserve diagnostics and the raw properties fallback.
- Report access failures more precisely and continue past unreadable sysfs
  attributes. Restrict Yocto artifact searches to selected locations.
- Put mount state, capacity context and severity in findings. Omit inapplicable
  sections and show version banners written to stderr.
- Extend integration tests and replay the supplied 0.3.0 archives.

## 0.3.0

- Fix AWK syntax and quoting failures reproduced from iris and Neon. Probe
  timeout capabilities and distinguish empty, partial and normal stderr output.
- Restore bounded private DTS, DTB and raw device tree collection. Report
  effective node state through unavailable ancestors.
- Separate build provenance and release from distribution identity. Detect
  OpenEmbedded CPEs and infer libc family from loader metadata when necessary.
- Add read-only LVM inventory, filesystem and inode capacity, nested overlay
  backing analysis, optional health queries and configurable thresholds.
- Summarise RAUC slots without colour or row limits. Use non-activating D-Bus
  queries and identify custom update service and timer evidence.
- Improve Debian package-state and ownership analysis and flag target clock
  conflicts with recorded build dates.
- Add an optional build-host profile, runtime comparison, schema 3 documentation
  and automated replay of all three private reference archives.

## 0.2.0

- Separate OS identity from base distribution, package tools and Yocto build evidence.
- Add Debian package state, audit and architecture details, APT cache origins,
  preferences, signing fingerprints, conffile summaries and opt-in history.
- Inventory exposed Yocto build identity, feeds, deployed manifests and SPDX/SBOM
  artifact locations.
- Build a passive storage layout from sysfs, mountinfo and cached udev data.
  Report partition byte ranges, separate duplicate UUID groups, overlay paths,
  device-mapper relationships, flash and eMMC metadata.
- Extend boot, device tree, hardware binding, kernel and service evidence. Collect
  read-only update framework status and configuration where available.
- Version the JSON schema at 2. Add duration, stderr and specific collection
  statuses, retain partial output, and provide inventory comparison.
- Reduce sensitive data collection and keep boot environment access opt-in. The
  old raw device tree, direct `blkid` and bus listing paths that could require
  device access are represented by passive alternatives.
- Add automated Debian, BusyBox, fixture, archive, confidentiality and error
  handling checks.
