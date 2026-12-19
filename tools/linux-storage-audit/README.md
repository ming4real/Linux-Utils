# Linux Storage Audit

`linux-storage-audit.sh` 0.2.1 is a standalone, read-only POSIX shell audit
for Linux. It reports capacity and inode pressure, measured storage consumers,
and conditional recovery opportunities with their evidence and risks.

## Run an audit

```sh
sh linux-storage-audit.sh --quick --output -
sh linux-storage-audit.sh --deep --mount / --output -
sh linux-storage-audit.sh --quick --mount /srv/yocto --build-dir /srv/yocto/build --format json --output -
ssh appliance '/usr/local/bin/linux-storage-audit.sh --quick --redact --format json --output -'
```

Stdout requires no local scratch storage. The default writes a private
`results/storage-audit-YYYYMMDDTHHMMSSZ.HOSTNAME.txt` under the invocation
directory. JSON uses `.json`. A collision adds a numeric suffix starting at
`.2`. An explicit output file must be new and its parent must exist.

| Option | Behaviour |
| --- | --- |
| `--quick` | Default. Measure targeted cleanup and build scopes when available, with limited file discovery. |
| `--deep` | Attempt complete visible directory accounting of the selected filesystems within a longer time budget. |
| `--mount PATH` | Select an exact mounted path. Repeat to select multiple filesystems. |
| `--all-filesystems` | Include local volatile and loop-backed views. Mutually exclusive with `--mount`. |
| `--build-host` | Enable the build-host profile. Supply an existing project or build to collect its paths. |
| `--project-dir PATH` | Inspect an existing project and look for configured builds in bounded neighbouring directories beneath it. Repeatable and enables the build-host profile. |
| `--build-dir PATH` | Inspect an existing configured build and look for other configured builds beneath it. Repeatable and enables the build-host profile. |
| `--format text\|json` | Select the report format. |
| `--output PATH` | Write one report. A single dash streams it to stdout. |
| `--verbose` | Include progress on stderr and additional mount, file and probe evidence in text. |
| `--redact` | Use `anonymous` and report-local aliases for paths and devices. Hide mount options and process identities. Skip home-directory descent from the root walk. |
| `--help`, `--version` | Print usage or the utility version. |

## Storage accounting and recovery

- **Directory accounting.** Where `du` supports byte units, NUL-delimited
  paths and explicit mount exclusions, one traversal per selected view
  supplies directory totals to the build, cleanup and ranking sections.
  Deep mode walks the mount root. Quick mode groups disjoint targeted
  operands in one invocation, or walks the selected view when it has no
  targeted operands. Selected views share 45 seconds in quick mode and
  150 seconds in deep mode. The report identifies timeouts, permission
  errors and missing totals. Stock BusyBox `du` lacks the necessary
  exclusions and delimiter support. The boundary-pruned find/stat fallback
  reports its own elapsed, entry and hard-link limits. Without `timeout`,
  the fallback uses a depth- and entry-limited sample.
  [GNU du reference](https://www.gnu.org/software/coreutils/manual/html_node/du-invocation.html)
- **Allocation and attribution.** Inclusive directory totals include visible
  descendants in the measured view. Each multiply linked inode is charged
  once per native traversal, to the first path visited. When the report
  shows exclusive attribution, it subtracts the nearest independently
  tracked descendant scopes from that inclusive total. A directory can
  differ from a standalone `du` on that directory if another in-scope
  directory received the hard-link charge. Conditional recovery depends on
  eligible inodes and the stated checks. A build review ceiling excludes
  known protected scopes and requires independent confirmation of build
  obsolescence, protected artifacts and external hard links.
- **File discovery.** A separately bounded find pass ranks individual files,
  identifies rotated or archived logs and gathers other file-specific
  evidence. Native directory totals survive a file limit or timeout.
  Native directory apparent sizes are unavailable, while ranked files
  retain both allocated and apparent sizes. APT eligibility uses a bounded
  direct-file pass independent of ranking. File classification may still
  be partial when the enclosing directory's allocation is complete.
- **Filesystem views.** Same-device bind views and nested mounts are pruned.
  The merged roots of recognised Docker and containerd overlays are excluded
  from traversal. Their backing filesystems are reported where the upper
  paths are visible. Network, pseudo and unrecognised filesystem types
  stay outside the walk. The capacity report distinguishes used space,
  space available to unprivileged writers and free blocks unavailable to
  them. For readable ext devices, `tune2fs -l` can also report the configured
  reserve. Adjusting that reserve is a separate capacity decision with an
  operational safety margin. [OverlayFS documentation](https://docs.kernel.org/filesystems/overlayfs.html)
  · [tune2fs reference](https://manpages.debian.org/trixie/e2fsprogs/tune2fs.8.en.html)
- **Conditional recovery.** Identification confidence, measurement
  confidence, removal risk and potential recovery are separate fields.
  Eligible downloaded archives and recognised package indexes can have
  numerical estimates on writable ext filesystems when accounting is
  complete. The estimates exclude multiply linked files, active download
  staging and repository release/signature metadata. Confirm configured
  paths, offline requirements, retention and repository availability first.
  Manager figures and unquantified candidates are kept separate from these
  totals. [APT reference](https://manpages.debian.org/trixie/apt/apt-get.8.en.html)

## System-specific evidence

- **Debian:** APT locations come from `apt-config` when its static paths can
  be read. An autoremove simulation runs with downloads and cache writes
  disabled. Package-declared sizes remain separate from observed filesystem
  allocation. The audit groups versioned kernel packages, boot artifacts
  and modules by release, identifies tracking metapackages, protects the
  running kernel and identifies possible fallbacks for review. A focused
  audit skips installed package and simulation evidence when the package
  database is outside the selection.
- **Docker and containerd:** The audit checks for a visible daemon and uses an
  existing local Unix socket. Docker queries collect its configured data
  root, `docker system df` summaries and selected container, image and volume
  fields. Containerd provides bounded namespace, image, container and task
  evidence where supported. The report distinguishes shared image sizes,
  manager-reported reclamation, measured writable layers, large logs,
  possible core dumps and logging retention options. Docker's size query
  can itself traverse storage. Docker uses a supported formatted query or
  parses the standard table. The summary shows manager-reported figures
  separately from conditional filesystem recovery. A focused audit queries
  managers only when their backing store is indicated on a selected view.
  File-based footprints remain available
  when the daemon or socket is unavailable. Preserve persistent volumes and
  administer cleanup through the manager. [Docker storage usage](https://docs.docker.com/reference/cli/docker/system/df/)
  · [Docker inspection](https://docs.docker.com/reference/cli/docker/inspect/)
- **Yocto:** OpenEmbedded identity can come from CPE, release markers or
  distribution ID. Cached labels and RAUC configuration show possible
  update and recovery partitions. Firmware and recovery evidence is
  protected. Build inspection reads allowlisted static settings, expands
  simple path references, and records build roots, owners, lock files and
  visible BitBake processes. Allocations cover identifiable work, deploy,
  sysroot, history, log and shared cache paths. Source archives and Git
  objects under a download directory are grouped with that directory.
  Shared caches appear once with their associated builds. Configured builds
  with no observed BitBake process or lock are candidates for owner review.
  Historical use and safe removal still require confirmation. The audit never runs BitBake,
  evaluates project scripts or executes cleanup recommendations.

Only standard target-side tools are required for the core audit. Missing
mount information skips automatic traversal. Filesystem statistics fall back
to `df` when `stat -f` is unavailable. Deleted-open evidence depends on access
to `/proc/PID/fd` and the visible process namespace. File-based probes observe
a changing filesystem. Reconciliation is limited to complete, non-redacted
visible ext views, and differences can still reflect hidden mount contents,
filesystem metadata or open files.

Redaction reduces exposure and retains useful software identity. Treat
reports as private and review them before sharing. [JSON schema](SCHEMA.md)
· [Validation report](VALIDATION.md)

## Tests

```sh
PYTHONDONTWRITEBYTECODE=1 python3 -m unittest discover -s tools/linux-storage-audit/tests -v
```

The tests use disposable filesystem trees, synthetic mount tables and stubbed
manager responses. The chroot tests skip when BusyBox, user namespaces or
chroot are unavailable. Python is used by the tests.
