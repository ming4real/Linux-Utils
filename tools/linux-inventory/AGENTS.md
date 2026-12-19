# Linux System Inventory

Document Linux systems, embedded targets, build hosts and Yocto/OpenEmbedded development environments through raw evidence and structured analysis.

## Collection architecture

- Keep common Linux collectors independent of distribution-specific, update-framework and build-host collectors.
- Detect capabilities rather than assuming them from distribution names.
- Preserve existing collector identifiers, command-line options and output compatibility where practical.
- Optional profiles must not unnecessarily increase normal embedded target collection cost.
- Collect complete live device tree information where accessible and permitted, with a fallback when dtc is unavailable.

## Evidence and interpretation

Distinguish:

- Distribution, base distribution, build system, build-system release and firmware version.
- Configured capabilities, runtime state and verified functionality.
- Described, enumerated, driver-bound and operational hardware.
- Partition capacity, filesystem capacity and available space.
- Persistent, volatile, shared and slot-specific storage.
- Installed bootloader packages and actual bootloader versions.
- Booted slots, activated slots and explicitly reported slot health.

Do not infer exact build releases, hardware functionality, security enforcement or update health from insufficient evidence.

Systems without package managers are valid. File-based software inventories are not authoritative package manifests.

## Collection status

Classify evidence accurately:

- Successful, empty, warning or partial.
- Missing command or file.
- Insufficient permissions.
- Unsupported or not applicable.
- Omitted, failed, timed out or truncated.

Normal stderr output is not necessarily a warning. Preserve diagnostics and distinguish permission failures from valid empty results.

## Build-host and Yocto project collection

- `--build-host` documents development tools, host capabilities, limits and containers.
- `--project-dir` documents intended builds and source configuration.
- `--build-dir` documents an existing configured build.
- Support kas and conventional OpenEmbedded projects without assuming Poky.
- Distinguish configured repository revisions from actual checkouts.
- Distinguish literal configuration from evaluated BitBake values.
- Restrict discovery to supplied directories.
- Keep expensive usage calculations explicitly opt-in.
- Do not execute BitBake, source arbitrary setup scripts, fetch repositories or create builds automatically.
- Record original resource limits before applying collector restrictions.

## Update frameworks

Identify installed and custom update integrations through configuration, services, timers and runtime evidence.

Distinguish installed software from operational update capability.

Use read-only status queries. Bootloader environments remain explicitly opt-in.

## Reports and comparison

Preserve:

- `summary.md`
- `summary.tsv`
- `inventory.json`
- `manifest.tsv`
- `collection.log`
- Categorised raw evidence.

Provide contextual findings with severity and supporting evidence. Consider filesystem purpose and access mode when assessing capacity.

Separate static and volatile information.

Inventory comparison must distinguish actual system changes from differences in privileges, collection profiles, collector availability and schema versions.

Do not modify source inventories.

## Regression systems

Maintain compatibility with representative environments:

- Dingle: Debian development server, LVM, Docker and kas.
- Iris: Debian-derived embedded system, PREEMPT_RT and RAUC.
- Neon: minimal Yocto production system, read-only rootfs, overlays and SWUpdate.

Test relevant optional profiles and collector behaviour. Distinguish evidence replay from live system validation.