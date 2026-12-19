# Embedded Linux System Inventory

`linux-inventory.sh` 0.4.1 captures an evidence-based inventory of a running
Linux system. It uses POSIX shell and works with BusyBox ash. Run it on the target
and place the output on a writable filesystem, including when the root mount is
read-only.

## Requirements

- Linux with the available portions of `/proc` and `/sys` mounted by the system.
- Standard shell utilities including `awk`, `cat`, `date`, `mkdir`, `mktemp`,
  `rm`, `sh`, `tr`, `uname` and `wc`. BusyBox applets can supply these.
- Optional `timeout` with `-k` support for command deadlines. The default is
  15 seconds per command with an overall 1,800-second collection budget. The
  collector probes whether the utility supports a KILL grace period. Without an
  available timeout utility, the overall deadline is checked between commands.
- Optional `tar`, `gzip` and `chmod` for archives, and `diff`, `sort` and `cmp` for
  comparison. Package tools, `gpg`, `systemctl` and framework clients are used
  when available. Bash, Python and jq are unnecessary for collection.

Unprivileged execution is supported. The manifest reports permissions and
capability failures. Run from an administrative shell when you need access to
restricted evidence. The script searches standard administrative paths. Its system queries are read-only.
It uses kernel-enumerated devices and existing storage metadata.

## Collection modes

| Option | Evidence |
| --- | --- |
| `--basic` | System identity, kernel, storage, boot, network and core hardware |
| `--full` | Default. Adds peripheral, software, service, update and security evidence |
| `--runtime` | Processes, system counters, temperatures, frequencies, service resources and available local container listings |
| `--logs` | Bounded kernel, journal and available package history logs, plus recent logs for up to 20 failed systemd services |
| `--config` | Additional selected boot and system configuration |
| `--boot-env` | Calls `fw_printenv` and records allowlisted slot and boot counter values |
| `--sanitize` | Reduced collection with an allowlist for sensitive sources. Incompatible with private options such as `--logs`, `--config`, `--boot-env`, `--device-tree` and `--storage-health` |
| `--output DIR` | Parent directory for the inventory. Default is `./results/` from the invocation directory |
| `--archive` | Also generates a gzip-compressed tar archive |
| `--timeout SEC` | Optional per-command deadline |
| `--deadline SEC` | Overall collection budget |
| `--device-tree` | Request raw live tree evidence in basic mode. Ordinary full mode already attempts it. |
| `--storage-health` | Optional read-only SMART/NVMe queries. ATA SMART skips drives in standby where supported. |
| `--fullness PCT`, `--capacity-gap PCT` | Report local filesystem utilisation and partition capacity gaps above these thresholds (defaults 90% and 10%) |
| `--build-host` | Development tools, host capabilities, and available local container evidence |
| `--build-dir DIR`, `--project-dir DIR` | Inspect only supplied build and project locations. Require `--build-host`. |
| `--kas-config FILE` | Inspect one configuration and its local includes. Requires `--project-dir`. Relative names resolve within that project. |
| `--build-usage` | Additional directory and container storage calculations. Requires `--build-host`. |
| `--compare [--runtime] [--format markdown\|json] [--output DIR] OLD NEW` | Compare saved directories. Select a stdout format or save both reports. |

```sh
sh linux-inventory.sh --help
sh linux-inventory.sh --basic --output /mnt/usb
sh linux-inventory.sh --full --runtime --sanitize --archive --output /mnt/usb
sh linux-inventory.sh --full --logs --config --output /mnt/usb
sh linux-inventory.sh --build-host --build-dir /yocto-build/build --output /mnt/usb
sh linux-inventory.sh --build-host --project-dir /src/platform --kas-config kas/product.yml
sh linux-inventory.sh --compare /mnt/usb/old-inventory /mnt/usb/new-inventory
sh linux-inventory.sh --compare --output ./results /mnt/usb/old-inventory /mnt/usb/new-inventory
```

The collector creates the output directory if needed. Absolute and relative
paths are supported, including quoted paths with spaces. Each inventory uses
`inventory.YYYYMMDDTHHMMSSZ.HOSTNAME`, where the timestamp comes from the target UTC
clock and the hostname is made safe for use in a path. Missing or unusable
hostnames become `unknown-host`, and `--sanitize` uses `anonymous`. A collision
adds a numeric suffix starting at `.2`. An optional `.tar.gz` archive uses the
same basename as its directory.

Treat every inventory as sensitive. Sanitisation reduces disclosure risk but
cannot guarantee that an inventory contains no sensitive information. Review the
summary, raw evidence, stderr and archive before sharing. Packages, device names,
firmware identifiers and metadata may identify a system. Ordinary mode exposes
additional information such as addresses, mount paths and selected update status.
Full ordinary mode can include the complete live device tree via `dtc` or a
size-limited raw property archive, plus the firmware DTB when accessible. These
files can contain board identifiers, addresses and proprietary hardware details.
Compiler warnings on a complete DTS are recorded alongside the source.
Unavailable, incomplete or truncated DTS collection can fall back to raw
properties. The inventory also retains aliases and effective node status where
the kernel exposes them.
Opt-in logs may contain credentials logged by local services. The collectors
select public APT key fingerprints and Debconf template names and types. They
exclude authentication files, private keys, process environments and arbitrary
application configuration. Generated files and archives use a restrictive umask.

## Reading the evidence

Start with `summary.md` for release and base identity, partition geometry, update
slots, hardware bindings, packages, failed services, security observations and
collection limitations. The evidence directories preserve raw command output and
derived tables. Timing, performance, process and service state describe the
collection window.

- The storage layout joins sysfs geometry, mount information and the existing
  udev cache. Offsets and capacities are in bytes and partition ends are
  exclusive. Filesystem UUID and partition UUID duplicate groups are independent.
  An empty duplicate report only covers identifiers visible in the cache.
  `mount-layout.tsv` records mount and superblock options and classification.
  `filesystem-capacity.tsv` distinguishes block geometry, filesystem capacity,
  used and available bytes, available inodes and the difference between free
  and available bytes. Findings distinguish low spare capacity on read-only
  mounts from the risk of failed writes on writable mounts. Partition gaps
  include the filesystem type, measured sizes and context about geometry,
  metadata and reserved space. `overlay-mounts.tsv` uses mount boundaries and the upper
  directory's backing filesystem, including through nested overlays. Slot
  assignments and shared labels are reported with their evidence. They describe
  the observed design and cannot establish persistence across every update.
  LVM metadata queries use `--readonly --nohints` when LVM is detected and
  reporting tools are available. Permission-limited reports retain returned
  rows and diagnostic output. Device-mapper and sysfs evidence remain available
  independently. Privileged execution may be needed for complete metadata,
  and runtime thin-pool usage may be missing in read-only mode.
  [LVM read-only reporting](https://man7.org/linux/man-pages/man8/lvs.8.html)
- Package-manager availability and OS identity are independent. Debian APT
  origins are matches for the installed version in the local cache. Multiple
  matching origins are reported. A package whose version occurs only in the
  installed database could be locally installed or from an index no longer
  available. Repository availability is outside the collection. Source and
  preference collection uses standard APT locations and reports selected configured
  paths in `apt-configuration.txt`.
- Yocto evidence comes from known on-target release and build files, published
  package manifests, buildhistory fields and SBOM artifact paths. Artifact
  discovery checks selected on-target locations and conventional deploy paths
  beneath explicitly supplied build or project directories. An image or
  machine identifier is reported only when a source exposes it.
- Read-only update collectors use RAUC configuration and structured D-Bus
  properties and methods with activation disabled. Saved RAUC text can be
  replayed by the same analysis. Live status requires a compatible `busctl`
  and a running RAUC service. Other collectors use OSTree
  deployment status, Mender artifact identity, SWUpdate component metadata and
  socket presence, and Aktualizr version, configuration paths and systemd service
  evidence where supported. Executable presence alone establishes availability.
  [RAUC D-Bus reference](https://rauc.readthedocs.io/en/latest/using.html)
  · [SWUpdate reference](https://sbabic.github.io/swupdate/2025.12/sw-description.html)
  · [Mender client command reference](https://github.com/mendersoftware/mender/blob/master/src/mender-update/cli/cli.cpp)
- Hardware evidence distinguishes device tree description, enumeration, driver
  bindings and observed states such as a DRM connector status. An unbound device
  may require no individual driver. Match kernel configuration against runtime
  evidence before drawing conclusions about active services or security policy.

## Build-host profile

The build-host report summarises platform, CPU, memory, swap, pressure, tools,
virtualisation and available storage. Process limits describe the invoking
shell’s inherited limits. Child collection commands retain their file-size cap.
Container queries use local sockets and selected fields. BitBake outside the
current PATH is normal for an unconfigured shell.

- `--project-dir` records local Git HEAD, branch and working-tree state. It
  inspects kas configurations in the project root and conventional kas
  directories. `--kas-config` selects a specific file. Optional Python 3 and
  PyYAML parse the declared machine, distribution, targets, repositories and
  layers. Local includes are inspected within the supplied project, including
  includes from local checkouts named in the current file. Each declaration
  retains its source, so multiple profiles and overrides remain visible.
  Discovery consolidates aliases by Git checkout root or canonical layer
  directory. Distinct layers within one checkout keep their own records.
  [kas project configuration](https://kas.readthedocs.io/en/latest/userguide/project-configuration.html)
- `--build-dir` records allowlisted static BitBake declarations, including
  layer paths, package and image formats, parallelism and cache and deployment
  paths. Simple absolute and `TOPDIR` paths are shown when resolvable. Expressions
  and assignment operators remain visible. Inspecting a project or build
  directory uses existing files and runs without BitBake or kas evaluation.
  Manifests and SBOMs are indexed by path. An accessible search location
  with no artifacts is a valid empty result. Configured search results record
  missing directories, unresolved expressions and denied access. Cache sizing
  and container storage usage require `--build-usage`.
- Local tool versions are checked against the documented Kirkstone, Scarthgap
  and Wrynose minima when corresponding layer declarations or kas branch
  selections are available. Results apply to the current PATH. Wrynose host
  distribution support is assessed independently from tool versions.
  [Kirkstone requirements](https://docs.yoctoproject.org/kirkstone/brief-yoctoprojectqs/)
  · [Scarthgap requirements](https://docs.yoctoproject.org/scarthgap/brief-yoctoprojectqs/)
  · [Wrynose 6.0 system requirements](https://docs.yoctoproject.org/6.0/ref-manual/system-requirements.html)
- `system/build-correlation.tsv` records available host, checkout, build,
  artifact and image identifiers with their evidence sources. Establish
  deployment provenance using an independent build or deployment record.

Vendor-specific executable extensions are deferred. The built-in evidence covers
generic update unit and drop-in names, timers, executable paths and vendor slot
parameters. A future extension could accept a declarative, allowlisted mapping
of evidence paths and fields without executing vendor scripts.

## Output format and comparison

[SCHEMA.md](SCHEMA.md) documents JSON schema 3 and the retained TSV columns.
Completed output lives in `summary.md`, `summary.tsv`, `manifest.tsv`,
`inventory.json` and the categorised evidence directories. Files can contain
partial data after timeouts or permission failures. Where supported, each output
stream is limited to approximately 4–8 MiB.

Comparison uses common, successfully collected evidence. It compares installed
packages and services, hardware and kernel evidence, stable storage geometry
and mount access, boot and update evidence, and project and build settings.
Collection privileges, profile, schema, version and evidence availability are
shown in their own sections. A capacity measurement unavailable on one side
appears as a coverage difference. Mount additions and removals come from
mount information. Default comparison skips timestamps, process IDs, runtime
service rows and dynamic filesystem utilisation. Add `--runtime` for selected
volatile evidence. The report also flags conflicting target clock evidence.

The default stdout format is Markdown. Use `--format json` for JSON, or
`--output DIR` to create a private comparison directory containing
`comparison.md` and `comparison.json`. Older inventories are compared where
evidence is compatible. Saved raw mount information can supply mount access
when the normalised mount table is unavailable.

## Tests

```sh
sh -n linux-inventory.sh
PYTHONDONTWRITEBYTECODE=1 python3 -m unittest discover -s tests -v
```

The Python standard-library test suite runs independently of the collector.
It exercises literal AWK transformations on available GNU Awk, Mawk and
BusyBox Awk engines and replays private reference archives when present.
Private replays look in the utility’s ignored `results/` directory or
`INVENTORY_REFERENCE_DIR`. Set `INVENTORY_LEGACY_REFERENCE_DIR` for the
older Iris archive and Verdin inventory when stored separately.
Synthetic fixtures contain fabricated identifiers. Do not copy the original
archives into public publications or repositories.
Chroot fixtures use a local BusyBox, user namespaces and `chroot`, and skip when
those prerequisites are unavailable. See [VALIDATION.md](VALIDATION.md) for the
tested matrix and remaining coverage gaps.
