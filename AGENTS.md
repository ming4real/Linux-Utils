# Linux-Utils

Reusable Silicon Blade Consultants utilities for Linux engineering, system administration, embedded development, diagnostics and customer system assessments.

## Compatibility

- Prefer standalone POSIX shell utilities for target-side execution.
- Support Dash, BusyBox ash and Bash in POSIX mode.
- AWK code must support GNU Awk, Mawk and BusyBox Awk.
- Avoid mandatory Bash, Python, jq or additional target-side dependencies.
- Support minimal embedded systems, general-purpose distributions, read-only root filesystems and privileged or unprivileged execution.
- Detect command availability and supported options. Prefer `/proc` and `/sys` where appropriate.

## Safety

- Utilities are non-destructive by default.
- Diagnostic and audit utilities must not modify the inspected system except for requested output and temporary working files.
- Do not automatically install packages, change configuration, manage services, delete data, modify storage, change bootloader state or perform active hardware probing.
- Do not automatically invoke sudo or access remote services.
- Separate remediation from diagnostics. Destructive operations require explicit authorisation and should support dry-run where practical.
- Avoid expensive scans, unintended filesystem traversal and excessive output.

## Collection integrity

- Continue after individual collection failures. Preserve partial evidence and record limitations.
- Apply appropriate timeouts and output limits.
- Distinguish original system state from changes introduced by the collection process.
- Missing evidence does not establish missing functionality.

## Confidentiality

- Do not collect credentials, password hashes, private keys, unrestricted environments or credential stores.
- Document and explicitly enable sensitive collection.
- Support reduced or sanitised collection where appropriate; do not guarantee anonymity.
- Use restrictive output permissions.
- Never commit raw production or customer inventories or transmit them automatically.

## Common interfaces

Use applicable options consistently:

- `--help`
- `--version`
- `--output DIR`
- `--archive`
- `--sanitize`
- `--verbose`
- `--quiet`
- `--dry-run`

Default output: `./results/`, relative to the invocation directory.

Naming: `TYPE-DATE.HOSTNAME`, using UTC `YYYYMMDDTHHMMSSZ`.

Example: `inventory-20261218T140500Z.dingle.tar.gz`.

Use matching directory and archive basenames, safe hostname components and collision-safe creation. Anonymise hostname components in sanitised mode. Never overwrite previous results implicitly.

Exclude generated results from Git.

## Structure and releases

- Keep utilities independently deployable.
- Share implementations only where there is a genuine maintenance benefit.
- Prefer Markdown reports, JSON structured output and TSV or plain text evidence.
- Document and version machine-readable schemas.
- Version each utility independently using semantic versioning.
- Update the affected utility's README, CHANGELOG and tests.
- Use synthetic or sanitised regression fixtures.
- Do not modify unrelated utilities.