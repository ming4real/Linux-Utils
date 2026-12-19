# Linux Storage Audit 0.2.1 validation

## Dingle v0.2.0 evidence

The Debian 13 root walk reconciled to within 34.6 MiB of 61 GiB used.
On the separate 556.6 GiB Yocto volume, quick and deep accounted for
93.6 GiB and 153.6 GiB respectively. The deep report recorded failures
after 1,023,202 and 1,287,953 entries in two scopes. Its generic
failure labels leave the underlying exit causes undetermined.

The v0.2 walker sent metadata for every entry through a shell pipeline
and an AWK renderer. It classified files and updated ancestor totals
even after the file ranking cap. Separate nested scopes pruned their
scheduled children and then rolled child totals back into their parents.
That explains the repeated scope rows. It provides no evidence that
the same files were counted twice. The fixed 150,000-inode hard-link
table omitted newly encountered multiply linked inodes after filling
up. Deploy and sysroot scopes reported that limit. The directory
rollups covered the whole observed subtree. Cleanup sizes counted only
files assigned to the candidate category. That difference produced the
conflicting figures for the same path.

The root report's 155.2 MiB was a conditional filesystem recovery
estimate. Docker's 15.18 GB was the manager's estimated reclaimable
image storage. Both figures now appear together in the text summary
with their own scope.

A local Docker client check reproduced the configuration warning
caused by supplying /dev/null where Docker expects a directory.
Using /proc/self/fdinfo isolated the client configuration without
that warning or a scratch directory. The check used context show
and did not contact the daemon.

## Controlled regression tests

All 16 storage-audit tests passed. The native fixtures compare totals
directly with GNU du under equivalent exclusions.

- Small fixtures with test-only lower limits exercised file enumeration
  and hard-link table exhaustion without building a million-entry tree.
  Native totals covered the entire measured scope, while rank discovery
  was explicitly bounded. Direct APT eligibility remained measurable.
  An APT evidence failure withheld the conditional estimate while
  preserving a successful directory measurement.
- Native and BusyBox fixtures covered nested scopes, same-device binds,
  merged overlays, sparse files, directory attribution, and hard links
  within and across build trees. Shared Yocto caches retained both build
  associations. Review ceilings excluded known deploy data.
- Simulated native failures exercised permission denial, nonzero exits,
  timeouts, killed or interrupted commands, and a successful command
  that emitted incomplete totals. Incomplete accounting withheld
  filesystem reconciliation and unverified recovery estimates.
- Other tests covered grouped logs and caches, successful Docker
  queries with warnings, Docker output-format fallback, focused manager
  filtering, Debian kernel and APT evidence, JSON, redaction, and
  private reports.

Dash, Bash POSIX mode and BusyBox ash syntax checks passed.
ShellCheck 0.10.0 passed at warning and error severity. A focused,
redacted local deep smoke test on the empty /dev/shm view returned
complete visible accounting and matched native du at zero bytes.

## Dingle comparison

Run from the repository root in Bash using the same account and mount
namespace for both measurements. The command writes a native top-level
breakdown and the focused deep audit to separate private files. Compare
the /yocto-build row in the TSV with the mount's observed_allocated_bytes
and accounting_status in the JSON.

```bash
(
  umask 077
  mount=/yocto-build
  stamp=$(date -u +%Y%m%dT%H%M%SZ)
  opts=(-x -B1 -d1 --exclude=.ssh --exclude=.gnupg --exclude=credstore --exclude=credstore.encrypted)
  while IFS= read -r child; do
    [[ $child == "$mount/"* ]] || continue
    opts+=("--exclude=$(printf '%s' "$child" | sed 's/[][?*\\]/\\&/g')")
  done < <(findmnt -lnR -o TARGET --mountpoint "$mount")
  du "§{opts[@]}" -- "$mount" > "dingle-$stamp-du.tsv"
  sh tools/linux-storage-audit/linux-storage-audit.sh --deep --mount "$mount" \
    --project-dir "$mount/playtech/neon-firmware-yocto" --format json --output "dingle-$stamp-audit.json"
)
```

Dingle's revised Yocto coverage and runtime remain unverified. Run
during a quiet period to reduce drift between walks. The native audit
retains a time budget; if it expires, the dedicated du run provides
an independent baseline. Complete visible totals still exclude
pruned mount contents and sensitive locations. Filesystem metadata,
unlinked open files and changing files can account for a difference
from used capacity. Confirm effective cache paths and retention
with the build owner before using any recovery figure.
