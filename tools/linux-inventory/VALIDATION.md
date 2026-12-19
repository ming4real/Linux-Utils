# Linux System Inventory 0.4.1 validation

## Automated checks

- All 35 tests passed with the private reference fixtures available.
- Shell syntax checks passed with Dash, Bash in POSIX mode and BusyBox ash.
- ShellCheck 0.10.0 passed at warning and error severity. The full lint report
  still includes informational notes for existing shell patterns such as
  embedded AWK quoting.
- The AWK suite compiled and exercised collector programs with GNU Awk, Mawk
  and BusyBox Awk. The project and layer fixtures returned `ok` without
  regex diagnostics.
- Fixture tests covered canonical Git checkout and layer paths, distinct
  layers in one repository, preserved kas and BBLAYERS provenance,
  multiline BitBake configuration, and consistent TSV, JSON and Markdown
  project summaries.
- Positive and empty artifact searches passed. Configured search fixtures
  distinguished missing directories, unresolved expressions and denied
  access. Resource-limit tests verified that inherited limits remain
  independent of the child output cap.

## Saved evidence replay

Dingle, Iris, Neon and the optional legacy Verdin evidence exercised the
existing hardware, package, storage, device-tree and update regressions.
Project Mac evidence in the newer Dingle archive records an empty
`yocto/artifacts.tsv`, consistent with the deliberate removal of build
outputs. The replay produced Wrynose prerequisite checks from the saved
project and host evidence. Synthetic inputs covered minimum versions met or
missed, missing tools, unknown versions and a separate distribution check.
[Wrynose 6.0 system requirements](https://docs.yoctoproject.org/6.0/ref-manual/system-requirements.html)

## Remaining manual validation

A live Project Mac run can confirm canonical paths on its original checkout
layout. Saved evidence and fixtures cover inventory interpretation. They
leave effective BitBake configuration, the build environment’s actual
toolchain and hardware collection unverified.
