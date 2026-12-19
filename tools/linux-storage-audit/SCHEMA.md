# Storage audit JSON schema 2

The report is one JSON object. Numerical sizes use bytes. Unknown measurements
are JSON `null`. The schema is independent of Linux System Inventory.

## Accounting and recovery

| Field | Meaning |
| --- | --- |
| `schema_version`, `script_version` | Integer `2` and the utility version string. |
| `started_utc`, `finished_utc` | Compact target UTC timestamps. An empty end time marks an interrupted stream. |
| `mode`, `redacted`, `build_host`, `scanner`, `system` | Collector options, find backend and host identity. |
| `accounting_backend`, `du_capability` | `native_du` or `find_fallback`, with the native capability outcome. |
| `filesystems` | Mount identity, access, capacity, allocation, available and free-unavailable bytes, inode pressure, overlay mapping and coverage. `ext_configured_reserve_bytes` is the configured reserve, independently of currently unavailable free blocks. `unaccounted_bytes` is supplied only for eligible complete accounting. |
| `accounting_operands` | Native `du` operands with mount ID, path and inclusive allocation when emitted. The operands are disjoint within each view. |
| `scans` | Scoped find passes with path, mount ID, status and entry count. `purpose` is `accounting` for fallback, `files` for native file discovery, or `apt` for direct-file eligibility. `exclusive_allocated_bytes` is populated by the fallback and excludes separately walked child scopes. `file_discovery_limited` describes the bounded file results. |
| `largest_consumers` | Ranked top-level directories, other retained directory measurements and observed files. Directory allocation includes measured child scopes. Native directory apparent size is null. `measurement_status` distinguishes complete visible accounting, partial accounting and an observed individual file. |
| `cleanup_candidates` | Ranked candidates, with IDs unique within the report. Includes structured allocation, conditional estimates, identification and size confidence, and removal risk. |
| `estimated_recovery_by_filesystem_and_risk` | Conditional totals and unestimated counts by filesystem and risk. Manager-reported reclamation is excluded. |

Compared with schema 1, `filesystems[].unaccounted_bytes` replaces
`used_minus_observed_bytes`, and `scans[].exclusive_allocated_bytes` replaces
`scans[].allocated_bytes`. These names distinguish a supported reconciliation
from a sample and a disjoint scope from an inclusive directory.
`walk_coverage` is `complete_visible`, `targeted`, `partial` or
`not_measured`. Native `accounting_status` describes the command result or
why traversal could not finish. `accounting_exit_code` is the native command
status when observed. `observed_allocated_bytes` sums measured operands or,
if a root walk ends before its total is emitted, available disjoint top-level
totals. An incomplete result can have null observed bytes. A successful
probe with diagnostics has status `warning` and exit code zero.

For a measured directory, `allocated_bytes` is its inclusive allocation
under the traversal's mount exclusions and one-charge-per-inode rule.
`exclusive_attributed_bytes` subtracts the nearest separately tracked
descendant scopes from a complete native measurement. This attribution is
within that traversal. Separate `du` invocations may assign hard-link
blocks to different paths. The exclusive field is null when that accounting
is unavailable.

A candidate retains `id`, `category`, `mount_id`, `resource`,
`allocated_bytes`, `estimated_recoverable_bytes`, `risk`, `confidence`,
`reason`, `evidence`, `recommendation`, `consequences` and `regeneration`.
`confidence` is retained for existing readers. The new
`identification_confidence`, `size_confidence`, `measurement_status` and
`recovery_conditions` give the distinct interpretations. `container` is
populated for associated findings when available. Risk uses `LOW`,
`REVIEW`, `HIGH` or `UNKNOWN`. Confidence uses `HIGH`, `MEDIUM`,
`LOW` or `UNKNOWN`. `allocation_scope` identifies an inclusive directory,
a classified observation or an unmeasured resource. When both forms exist,
`classified_observed_bytes` and `classified_measurement_status` describe
the subset identified from file evidence. A conditional
`estimated_recoverable_bytes` uses measured eligible APT inodes and the
stated checks. `conditional_review_ceiling_bytes` for a configured build
excludes known protected descendant scopes and stays outside the recovery
totals. It depends on verified inactivity and obsolescence, protected
outputs and external hard links.

## System-specific evidence and diagnostics

| Field | Meaning |
| --- | --- |
| `build_locations`, `build_environments` | Static and observed build paths with measured allocation and coverage. Environment entries include owner UID, visible BitBake activity, lock file evidence and review conditions. Shared download and sstate locations are each grouped by role and path, with `associated_builds` listing their builds. The legacy `build` and `evidence` fields retain one representative declaration. |
| `largest_installed_packages`, `apt_simulated_removals` | Metadata and simulated removals, kept apart from measured allocation and recoverable space. |
| `installed_kernel_packages`, `kernel_groups` | Versioned kernel and tracking metapackage evidence. Versioned groups provide observed boot and module allocation by filesystem and protect running and potential fallback releases. |
| `container_storage` | Store locations, Docker manager summaries, images, volumes, container state, writable layer and log measurements, log rotation settings, containerd metadata and counts of excluded merged views grouped by backing mount. Docker byte estimates are converted from the manager's rounded size labels. Image sizes can include shared layers and must not be added together. |
| `protected_partition_evidence`, `deleted_open_files` | Update and recovery clues and bounded verified unlinked inode observations. |
| `probes`, `warnings`, `next_steps` | Individual probe outcomes, collection limitations and recommended validation steps. |

A backing-only view can appear in the filesystem list with no independent
capacity measurement. In path-valued fields, a literal percent sign,
control byte or non-ASCII byte is represented as uppercase `%HH`.
Redacted output uses report-local path aliases and omits PIDs and mount
options. Identifiers and diagnostics are detailed in JSON and verbose text.
