# Inventory JSON schema, version 3

`inventory.json` is a UTF-8 JSON object assembled from `summary.tsv` and
`manifest.tsv`. Version 3 keeps the version 2 top-level layout and adds option
fields and evidence statuses. The schema version is independent of the tool
version.

| Member | Type | Meaning |
| --- | --- | --- |
| `schema_version` | integer | `3` for this release |
| `script_version` | string | Collector version, such as `0.4.1` |
| `collected_utc` | string | Target wall-clock time at collection start in `YYYYMMDDThhmmssZ` form. Check `system/clock-assessment.tsv` for conflicts with recorded build dates. |
| `mode` | string | `basic` or `full` |
| `options` | object | Boolean collection options |
| `system` | object | String-valued summary keys. Readers should tolerate additional keys. |
| `project` | array, optional | Project and configured build summary, emitted when summary records are available. |
| `evidence` | array | One object per recorded collection or omission |

The option fields are `reduced_collection`, `runtime`, `logs`, `config`,
`boot_env`, `build_host`, `build_usage`, `device_tree_requested` and
`storage_health`. `device_tree_requested` records the explicit switch. Full
ordinary collection attempts the tree regardless of that flag.

The system map retains existing release and hardware fields and adds
`build_system`, `build_system_release`, `image_build_identity`,
`image_build_timestamp`, `libc_family` and `libc_version`. Strings such as
`unknown`, `unavailable` and `none_detected` represent distinct evidence
outcomes. Consult `system/build-identification.tsv` and
`system/libc-identification.tsv` for confidence and sources.

Each evidence object has these members.

| Member | Type | Meaning |
| --- | --- | --- |
| `path` | string | Relative path of the intended evidence |
| `status` | string | Outcome described below |
| `exit_code` | integer or null | Command result or null when the command did not run |
| `source` | string | Collection command or evidence inputs |
| `duration_seconds` | integer or null | Whole elapsed seconds, using monotonic uptime when available |
| `stderr` | string or null | Relative path of saved diagnostics or normal stderr output |

| Status | Meaning |
| --- | --- |
| `ok` | Successful and produced evidence |
| `warning` | Successful with diagnostic output |
| `empty` | Successful with no entries, including designated tables with only a header |
| `partial` | Usable evidence retained alongside a reported failure or inaccessible entry |
| `unsupported` | Local tool or interface cannot perform the requested query |
| `missing_command` | Expected executable absent from the searched paths |
| `missing_file` | Expected source path absent |
| `insufficient_permissions` | Access blocked and no useful rows identified |
| `not_applicable` | A collector does not apply to the observed system |
| `omitted` | Collection policy, options or time budget excluded the source |
| `command_failure` | Command returned another failure |
| `timeout` | Command reached its deadline |
| `truncated` | File limit interrupted collection or a limit-sized result was detected |

A non-null exit code can accompany empty, partial or failed output. Stderr can
contain ordinary output for known commands such as `ssh -V`. An evidence path
with no command result may have no corresponding file. Whole-file readers should
check the collection outcome before interpreting empty output.

`summary.tsv` remains a headerless key/value table. The `manifest.tsv` columns
remain `path`, `status`, `exit_code`, `source`, `duration_seconds`,
and `stderr`. A TSV dash represents JSON null for the nullable fields.
Categorised tables have their own headers. Software and service filenames from
earlier collectors are retained where their evidence source is still applicable.

Version 0.3.1 appends `mount_access`, `capacity_severity`, `gap_severity` and
`gap_context` to `storage/filesystem-capacity.tsv`. The existing measurements
and `finding` column retain their positions. Severity values are
`informational`, `advisory`, `warning` and `critical`. A dash means the
corresponding finding was not raised.

## Additional 0.4.0 evidence

| TSV path | Columns |
| --- | --- |
| `build-host/project-git.tsv` | checkout, head, branch, working_tree |
| `build-host/kas-config.tsv` | source, kind, key, value, state |
| `build-host/build-settings.tsv` | source, setting, operator, value, state, resolved_value |
| `build-host/layers.tsv` | layer, setting, value, state |
| `build-host/yocto-prerequisites.tsv` | release, tool, observed_version, minimum, assessment |
| `system/build-correlation.tsv` | scope, field, value, state, evidence |

Build evidence uses `literal` for declared values, `inferred` for defaults,
and `resolved` for locally resolved paths. `expression` retains unevaluated
syntax. `partially_resolved` means that only part of a path list could be
expanded. `unavailable` marks unverified information. Correlation rows also
use `observed` for local measurements and `published` for reported image
fields. Each row describes its own source.

## Additional 0.4.1 evidence

| TSV path | Columns |
| --- | --- |
| `build-host/layer-discovery.tsv` | layer, source, declaration, reference |
| `build-host/repository-discovery.tsv` | checkout, source, declaration, reference |
| `build-host/project-summary.tsv` | scope, field, value, head, branch, working_tree, sources |
| `build-host/yocto-host-distribution.tsv` | release, distribution, version, assessment |
| `yocto/artifact-search.tsv` | setting, path, status |

Discovery files retain one row per distinct reference to a canonical
directory. The project summary consolidates paths and carries the discovery
methods in a comma-separated `sources` field. The optional JSON `project`
array contains the same summary. Entries have `scope`, `field` and `value`.
Repository entries also carry `head`, `branch` and `working_tree`. Observed
checkouts and layers carry a `sources` array. The Markdown project summary
uses the same records.

Tool assessments describe the current PATH. `satisfied` and `unsatisfied`
compare a recognised version with the minimum. `missing` means the executable
was unavailable, and `unknown` covers failed, unavailable or unrecognised
version evidence. `no_rule` marks a release with no embedded tool rules.
Host distribution assessments use `documented`, `legacy_tested`, `unlisted`
or `unknown` against the embedded Wrynose 6.0 documentation.

For configured artifact paths, `empty` means an accessible search returned
no entries, and `missing_directory` and `unresolved` identify different
reasons for a search to be unavailable. `found` indicates reported paths,
and `partial` indicates reported paths alongside denied reads. Fully blocked
paths use `insufficient_permissions`. `not_directory` and
`symlink_skipped` describe paths outside the existing discovery rules.
`yocto/artifacts.tsv` retains its existing path-only format.

## Comparison JSON, version 1

| Member | Meaning |
| --- | --- |
| `schema_version` | Integer `1`. Independent of the collected inventory schema. |
| `changes` | Array of objects with an `evidence` path and a `diff` array of unified-diff lines without file headers. |
| `collection_changes` | Array of `field`, `old` and `new` strings for collection metadata changes. |
| `coverage_changes` | Array of `path`, `old` and `new` strings for evidence availability changes. A capacity row can identify a mount using `#` after the evidence path. |
| `clock_warnings` | Array containing `old`, `new`, or both when clock evidence conflicts with recorded build dates. |

`collected` covers usable or verified-empty evidence. `not_recorded` means
the evidence has no manifest row. `measurement_unavailable` means a mount
has capacity measurements on the other side only. These coverage entries
describe available evidence.
