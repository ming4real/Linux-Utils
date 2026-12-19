#!/bin/sh
# Linux system inventory, v0.4.1.
# POSIX shell; intended for embedded Linux and BusyBox-based systems.
# No installation, hardware probing, or system configuration changes.

VERSION=0.4.1
umask 077
LC_ALL=C
export LC_ALL
MODE=full
RUNTIME=0
LOGS=0
CONFIG=0
SANITIZE=0
ARCHIVE=0
BOOT_ENV=0
OUTPUT=./results
TIMEOUT=15
DEADLINE=1800
DEVICE_TREE=0
STORAGE_HEALTH=0
FULLNESS=90
CAPACITY_GAP=10
BUILD_HOST=0
BUILD_USAGE=0
BUILD_DIR=
PROJECT_DIR=
KAS_CONFIG=
PATH=${PATH:+$PATH:}/usr/local/sbin:/usr/sbin:/sbin
export PATH
# Keep manager commands and local status clients independent of user config.
unset APT_CONFIG SYSTEMD_PAGER SYSTEMD_EDITOR ENV BASH_ENV
SYSTEMD_COLORS=0
export SYSTEMD_COLORS

usage() {
    cat <<'HELP'
Usage: linux-inventory.sh [OPTIONS]
       linux-inventory.sh --compare [--runtime] [--format markdown|json] [--output DIR] OLD_DIR NEW_DIR

Collect a local inventory (default: --full). Private logs and extra config are opt-in.
  --basic           Core hardware, OS, kernel, storage and network
  --full            Also cover peripherals, software, services and security
  --runtime         Include volatile performance and process information
  --logs            Include bounded system, failed-service and package logs
  --config          Include additional selected system configuration
  --boot-env        Explicitly allow fw_printenv (may contain secrets)
  --sanitize        Reduced, allowlisted collection; omits sensitive sources.
                    Incompatible with private log, config, device tree and health options.
                    Reduces disclosure risk. Review before sharing.
  --output DIR      Parent directory, created if needed (default: ./results/)
  --archive         Also create a .tar.gz; retain the inventory directory
  --timeout SEC     Per-command timeout if timeout(1) exists (default: 15)
  --deadline SEC    Overall collection budget in seconds (default: 1800)
  --device-tree     Also collect the complete tree in basic mode (private data)
  --storage-health  Query available NVMe and SMART devices (read-only, private)
  --fullness PCT    Flag local filesystems at this utilisation (default: 90)
  --capacity-gap PCT Flag filesystem-to-partition gaps (default: 10)
  --build-host      Include build tools, host capacity and local container evidence
  --build-dir DIR   Inspect configuration in this supplied build directory
  --project-dir DIR Inspect configuration and revisions in this supplied project
  --kas-config FILE Inspect one kas configuration within --project-dir, with local includes
  --build-usage     Include additional cache and container usage queries
  --compare         Compare saved inventories. Default output is Markdown on stdout.
                    --format json writes JSON to stdout. --output DIR saves both.
                    --runtime includes volatile snapshots.
  --version         Show version
  -h, --help        Show help

No root required, but some files/commands require root. Without timeout(1),
commands run without a time limit. Output and stderr are capped per command
where the shell supports file size limits. Output paths are relative to the
invocation directory. Inventories are named inventory.YYYYMMDDTHHMMSSZ.HOSTNAME in UTC,
with a numeric suffix on collisions. --sanitize uses anonymous as HOSTNAME.
HELP
}
die() { printf '%s\n' "linux-inventory: $*" >&2; exit 1; }
have() { command -v "$1" >/dev/null 2>&1; }

comparison_metadata() {
    directory=$1
    awk -F '\t' '$1=="privileged" {print $1 "\t" $2}' "$directory/summary.tsv"
    if [ -r "$directory/inventory.json" ]; then
        # Inventory metadata has a fixed set of scalar keys. Older inventories
        # without machine-readable profile fields leave those values unknown.
        awk '
            {
                line=$0
                while(match(line,/"(schema_version|script_version|mode|reduced_collection|runtime|logs|config|boot_env|build_host|build_usage|device_tree_requested|storage_health)"[[:space:]]*:[[:space:]]*("[A-Za-z0-9._-]+"|[0-9]+|true|false)/)) {
                    item=substr(line,RSTART,RLENGTH)
                    line=substr(line,RSTART+RLENGTH)
                    split(item,p,":"); gsub(/["[:space:]]/,"",p[1]); gsub(/["[:space:]]/,"",p[2])
                    if(!seen[p[1]]++) print p[1] "\t" p[2]
                }
                if($0~/^[[:space:]]*"system"[[:space:]]*:/) exit
            }
        ' "$directory/inventory.json"
    fi
}

comparison_report() {
    case "$1" in
        markdown)
            awk -F '\t' '
                function finish() {if(block) {print "```"; block=0}}
                $1=="evidence" {finish(); printf "\n## %s\n\n```diff\n",$2; block=1; next}
                $1=="diff" {print substr($0,6); next}
                $1=="collection" {
                    finish()
                    if(!metadata++) print "\n## Collection settings\n"
                    printf "- %s: %s → %s\n",$2,$3,$4; next
                }
                $1=="coverage" {
                    finish()
                    if(!coverage++) print "\n## Collection coverage differs\n"
                    printf "- %s: %s → %s\n",$2,$3,$4; next
                }
                $1=="clock" {finish(); printf "\nClock evidence for the %s inventory indicates its collection date may be unreliable.\n",$2}
                END {finish()}
            ' "$comparison/events" ;;
        json)
            awk -F '\t' '
                function q(s,   i,c,result) {
                    result="\""
                    for(i=1;i<=length(s);i++) {
                        c=substr(s,i,1)
                        if(c=="\\" || c=="\"") result=result "\\" c
                        else if(c=="\t") result=result "\\t"
                        else if(c~/[[:cntrl:]]/) result=result "?"
                        else result=result c
                    }
                    return result "\""
                }
                function entry(label) {return "{\"" label "\":" q($2) ",\"old\":" q($3) ",\"new\":" q($4) "}"}
                BEGIN {printf "{\n  \"schema_version\": 1,\n  \"changes\": ["}
                $1=="evidence" {
                    if(changes++) printf "]},"
                    printf "\n    {\"evidence\":%s,\"diff\":[",q($2)
                    lines=0
                }
                $1=="diff" {printf "%s%s",(lines++?",":""),q(substr($0,6))}
                $1=="collection" {settings[++n]=entry("field")}
                $1=="coverage" {coverage[++m]=entry("path")}
                $1=="clock" {clock[++k]=q($2)}
                END {
                    if(changes) printf "]}\n  "
                    printf "],\n  \"collection_changes\": ["
                    for(i=1;i<=n;i++) printf "%s%s",(i>1?",":""),settings[i]
                    printf "],\n  \"coverage_changes\": ["
                    for(i=1;i<=m;i++) printf "%s%s",(i>1?",":""),coverage[i]
                    printf "],\n  \"clock_warnings\": ["
                    for(i=1;i<=k;i++) printf "%s%s",(i>1?",":""),clock[i]
                    print "]\n}"
                }
            ' "$comparison/events" ;;
    esac
}

# Compare stable evidence only when both runs collected it successfully.
compare_inventories() {
    for directory do
        [ -r "$directory/summary.tsv" ] && [ -r "$directory/manifest.tsv" ] ||
            die "expected an inventory directory: $directory"
    done
    have diff && have sort && have cmp || die '--compare requires diff, sort and cmp'
    comparison=$(mktemp -d "${TMPDIR:-/tmp}/linux-inventory-compare.XXXXXX") || die 'cannot create comparison workspace'
    trap 'rm -rf "$comparison"' 0
    trap 'exit 130' INT
    trap 'exit 143' TERM
    : > "$comparison/events" || die 'cannot initialise comparison'
    runtime_files=
    if [ "$RUNTIME" -eq 1 ]; then
        runtime_files='services/failed.txt services/running.txt updates/services.tsv'
    fi
    for evidence in summary.tsv devicetree/compatible.txt devicetree/nodes.tsv kernel/config.txt \
        kernel/builtin-modules.txt hardware/device-bindings.tsv storage/layout.tsv storage/uuid-duplicates.tsv \
        boot/files.tsv boot/root-selection.tsv boot/redundancy.tsv updates/rauc-config.tsv updates/rauc-slots.tsv \
        updates/swupdate-components.txt updates/mender-artifact.txt software/dpkg.txt software/opkg.txt \
        software/rpm.txt software/apk.txt software/pacman.txt software/package-origins.tsv \
        yocto/build.tsv services/definitions.tsv services/enabled.tsv devicetree/effective-status.tsv \
        storage/mount-layout.tsv storage/overlay-mounts.tsv storage/filesystem-capacity.tsv \
        storage/block-relationships.tsv updates/custom-integration.tsv \
        build-host/project-config.tsv build-host/project-revisions.tsv build-host/project-git.tsv \
        build-host/kas-config.tsv build-host/build-settings.tsv build-host/layers.tsv $runtime_files; do
        input=$evidence
        if [ "$evidence" = storage/mount-layout.tsv ]; then
            for directory in "$1" "$2"; do
                if [ ! -r "$directory/$evidence" ] ||
                   ! awk -F '\t' '$1=="storage/mount-layout.tsv" && $2~/^(ok|warning|empty)$/ {ok=1} END {exit !ok}' "$directory/manifest.tsv"; then
                    input=storage/mounts.txt
                    break
                fi
            done
        fi
        for directory in "$1" "$2"; do
            [ -r "$directory/$input" ] || continue 2
            if [ "$evidence" != summary.tsv ]; then
                awk -F '\t' -v path="$input" '$1==path && ($2=="ok" || $2=="warning" || $2=="empty") {ok=1} END {exit !ok}' \
                    "$directory/manifest.tsv" || continue 2
            fi
            if [ "$evidence" = updates/rauc-slots.tsv ]; then
                awk -F '\t' '$1~/^updates\/rauc-(dbus|status)\.txt$/ && $2~/^(ok|warning)$/ {ok=1} END {exit !ok}' \
                    "$directory/manifest.tsv" || continue 2
            fi
        done
        case "$evidence" in
            summary.tsv)
                for side in old new; do
                    case $side in old) directory=$1 ;; new) directory=$2 ;; esac
                    awk -F '\t' '$2!="" && $2!="unknown" && $2!="unavailable" &&
                        $1 !~ /^(privileged|package_management|image_build_timestamp|clock_reliability|yocto_evidence)$/' \
                        "$directory/summary.tsv" > "$comparison/$side"
                done
                # A schema or collection profile change can add fields.
                awk -F '\t' 'FILENAME==ARGV[1] {seen[$1]=1; next} $1 in seen {print $1}' \
                    "$comparison/old" "$comparison/new" > "$comparison/keys"
                for side in old new; do
                    awk -F '\t' 'FILENAME==ARGV[1] {seen[$1]=1; next} $1 in seen' \
                        "$comparison/keys" "$comparison/$side" | sort > "$comparison/$side.sorted"
                done ;;
            storage/layout.tsv)
                # Compare stable geometry without cached identifiers or live mounts.
                for side in old new; do
                    case $side in old) directory=$1 ;; new) directory=$2 ;; esac
                    awk -F '\t' 'BEGIN {OFS=FS} {print $1,$2,$3,$5,$6,$7,$8,$9}' \
                        "$directory/$evidence" | sort > "$comparison/$side.sorted"
                done ;;
            storage/mount-layout.tsv|storage/overlay-mounts.tsv|storage/filesystem-capacity.tsv|updates/rauc-slots.tsv|yocto/build.tsv|services/definitions.tsv)
                for side in old new; do
                    case $side in old) directory=$1 ;; new) directory=$2 ;; esac
                    awk -v file="$input" -v runtime="$RUNTIME" '
                        BEGIN {OFS="\t"; if(file!="storage/mounts.txt") FS=OFS}
                        file=="storage/mounts.txt" {
                            for(i=7;i<=NF && $i!="-";i++) {}
                            if(i+3>NF || $5~/^\/(run|var\/lib\/(docker|containers))\// ||
                                $(i+1)~/^(proc|sysfs|cgroup2?|devpts|debugfs|securityfs|tracefs|configfs|bpf|mqueue|pstore|efivarfs|autofs|tmpfs|devtmpfs|ramfs|hugetlbfs)$/) next
                            access=($6~/^ro(,|$)/ || $(i+3)~/^ro(,|$)/)?"read_only":"writable"
                            print $5,$(i+1),access,$4,$6
                            next
                        }
                        file=="storage/mount-layout.tsv" {
                            if(NR>1 && $6!="virtual" && $6!="volatile" && $1!~/^\/(run|var\/lib\/(docker|containers))\//)
                                print $1,$3,$5,$6,$7,$8
                            next
                        }
                        file=="storage/overlay-mounts.tsv" {
                            if(NR>1 && $1!~/^\/(run|var\/lib\/(docker|containers))\//) print $1,$2,$3,$4
                            next
                        }
                        file=="storage/filesystem-capacity.tsv" {
                            if(NR>1 && $3!="overlay" && $3!~/^(tmpfs|devtmpfs|ramfs)$/) {
                                if(runtime) print $1,$2,$3,$4,$5,$6,$7,$8,$10
                                else print $1,$2,$3,$4,$10
                            }
                            next
                        }
                        file=="updates/rauc-slots.tsv" {
                            if(NR>1) print $1,$2,$3,$4,$5,$6,$7,$8,$9,$10
                            next
                        }
                        file=="yocto/build.tsv" && $2~/^(BUILD_TIMESTAMP|DATETIME|TIMESTAMP)[[:space:]]*=/ {next}
                        file=="services/definitions.tsv" && $1=="runtime_definition" {next}
                        {print}
                    ' "$directory/$input" | sort > "$comparison/$side.sorted"
                done ;;
            *)
                sort "$1/$evidence" > "$comparison/old.sorted" &&
                    sort "$2/$evidence" > "$comparison/new.sorted" || die "cannot read $evidence" ;;
        esac
        if [ "$evidence" = storage/filesystem-capacity.tsv ]; then
            # A failed df for one mount is a coverage difference. Mount
            # additions and removals are reported from mountinfo instead.
            awk -F '\t' 'FILENAME==ARGV[1] {old[$1]=1; next} $1 in old {print $1}' \
                "$comparison/old.sorted" "$comparison/new.sorted" > "$comparison/keys"
            for side in old new; do
                mv "$comparison/$side.sorted" "$comparison/$side.capacity" || die 'cannot prepare capacity comparison'
                awk -F '\t' -v side="$side" -v coverage="$comparison/capacity.coverage" '
                    FILENAME==ARGV[1] {shared[$1]=1; next}
                    $1 in shared {print; next}
                    {old=(side=="old"?"collected":"measurement_unavailable")
                     new=(side=="new"?"collected":"measurement_unavailable")
                     print "coverage\tstorage/filesystem-capacity.tsv#" $1 "\t" old "\t" new >> coverage}
                ' "$comparison/keys" "$comparison/$side.capacity" > "$comparison/$side.sorted"
            done
        fi
        cmp -s "$comparison/old.sorted" "$comparison/new.sorted" && continue
        diff -u "$comparison/old.sorted" "$comparison/new.sorted" > "$comparison/diff" ||
            [ "$?" -eq 1 ] || die "cannot compare $evidence"
        {
            printf 'evidence\t%s\n' "$evidence"
            awk 'NR>2 {print "diff\t" $0}' "$comparison/diff"
        } >> "$comparison/events"
    done
    for side in old new; do
        case $side in old) directory=$1 ;; new) directory=$2 ;; esac
        if [ -r "$directory/system/clock-assessment.tsv" ] &&
            awk -F '\t' '$1=="clock_warning" {found=1} END {exit !found}' "$directory/system/clock-assessment.tsv"; then
            printf '%s\n' "$side" >> "$comparison/clock"
        fi
        comparison_metadata "$directory" > "$comparison/collection.$side"
        INVENTORY_DATA="$directory" awk -F '\t' '
            NR>1 {
                state=($2~/^(ok|warning|empty)$/?"collected":$2)
                # Older collectors could report an exit-zero LVM denial as
                # a warning. Reclassify the saved diagnostic for coverage.
                if($1~/^storage\/lvm-(pvs|vgs|lvs)\.tsv$/ && $2=="warning" && $6==$1 ".stderr") {
                    file=ENVIRON["INVENTORY_DATA"] "/" $6
                    while((getline line < file)>0) {
                        if(tolower(line)~/permission denied|operation not permitted|access denied/) {
                            data=ENVIRON["INVENTORY_DATA"] "/" $1
                            state="insufficient_permissions"
                            while((getline row < data)>0) {
                                sub(/^[[:space:]]*/,"",row)
                                if(row!="" && row!~/^(PV[[:space:]]+VG|VG[[:space:]]+(VSize|LV))([[:space:]]|$)/) {
                                    state="partial"; break
                                }
                            }
                            close(data); break
                        }
                    }
                    close(file)
                }
                print $1 "\t" state
            }' \
            "$directory/manifest.tsv" > "$comparison/coverage.$side"
    done
    for kind in collection coverage; do
        awk -F '\t' -v kind="$kind" '
            BEGIN {OFS=FS; missing=(kind=="collection"?"unknown":"not_recorded")}
            FILENAME==ARGV[1] {old[$1]=$2; next}
            {new[$1]=$2}
            END {
                for(key in old) if(!(key in new) || old[key]!=new[key])
                    print kind,key,old[key],(key in new?new[key]:missing)
                for(key in new) if(!(key in old)) print kind,key,missing,new[key]
            }
        ' "$comparison/$kind.old" "$comparison/$kind.new" | sort >> "$comparison/events"
    done
    if [ -s "$comparison/capacity.coverage" ]; then sort -u "$comparison/capacity.coverage" >> "$comparison/events"; fi
    if [ -s "$comparison/clock" ]; then
        awk '{print "clock\t" $0}' "$comparison/clock" >> "$comparison/events"
    fi
    if [ -n "$COMPARE_OUTPUT" ]; then
        case "$COMPARE_OUTPUT" in /*) ;; *) COMPARE_OUTPUT=./$COMPARE_OUTPUT ;; esac
        mkdir -p "$COMPARE_OUTPUT" || die 'cannot create comparison output parent'
        reports=$(mktemp -d "$COMPARE_OUTPUT/comparison.XXXXXX") || die 'cannot reserve comparison output directory'
        {
            printf '# Linux inventory comparison\n'
            if [ ! -s "$comparison/events" ]; then printf '\nNo differences in shared evidence or collection coverage.\n'; fi
            comparison_report markdown
        } > "$reports/comparison.md" && comparison_report json > "$reports/comparison.json" ||
            die "cannot write comparison reports in $reports"
        printf 'Comparison: %s\n' "$reports"
    else
        comparison_report "$COMPARE_FORMAT" || die 'cannot render comparison'
    fi
}

if [ "${1-}" = --compare ]; then
    shift
    COMPARE_FORMAT=markdown
    COMPARE_OUTPUT=
    while [ "$#" -gt 0 ]; do
        case "$1" in
            --runtime) RUNTIME=1 ;;
            --format)
                case "${2-}" in markdown|json) COMPARE_FORMAT=$2 ;; *) die 'comparison format must be markdown or json' ;; esac
                shift ;;
            --output)
                [ -n "${2-}" ] || die '--output requires a comparison parent directory'
                COMPARE_OUTPUT=$2; shift ;;
            --) shift; break ;;
            -*) die "unknown comparison option: $1" ;;
            *) break ;;
        esac
        shift
    done
    [ "$#" -eq 2 ] || die '--compare requires two inventory directories'
    compare_inventories "$1" "$2"
    exit 0
fi

while [ "$#" -gt 0 ]; do
    case "$1" in
        --basic) MODE=basic ;;
        --full) MODE=full ;;
        --runtime) RUNTIME=1 ;;
        --logs) LOGS=1 ;;
        --config) CONFIG=1 ;;
        --sanitize) SANITIZE=1 ;;
        --archive) ARCHIVE=1 ;;
        --boot-env) BOOT_ENV=1 ;;
        --device-tree) DEVICE_TREE=1 ;;
        --storage-health) STORAGE_HEALTH=1 ;;
        --build-host) BUILD_HOST=1 ;;
        --build-usage) BUILD_USAGE=1 ;;
        --output|--timeout|--deadline|--fullness|--capacity-gap|--build-dir|--project-dir|--kas-config)
            [ "$#" -ge 2 ] || die "$1 requires an argument"
            case "$1" in --output) OUTPUT=$2 ;; --timeout) TIMEOUT=$2 ;; --deadline) DEADLINE=$2 ;; --fullness) FULLNESS=$2 ;; --capacity-gap) CAPACITY_GAP=$2 ;; --build-dir) BUILD_DIR=$2 ;; --project-dir) PROJECT_DIR=$2 ;; --kas-config) KAS_CONFIG=$2 ;; esac
            shift ;;
        --version) printf '%s\n' "$VERSION"; exit 0 ;;
        -h|--help) usage; exit 0 ;;
        *) die "unknown option: $1" ;;
    esac
    shift
done
# Arithmetic expansion treats a leading zero as octal on some shells.
while [ "${TIMEOUT#0}" != "$TIMEOUT" ]; do TIMEOUT=${TIMEOUT#0}; done
while [ "${DEADLINE#0}" != "$DEADLINE" ]; do DEADLINE=${DEADLINE#0}; done
for seconds in "$TIMEOUT" "$DEADLINE"; do
    case "$seconds" in ''|*[!0-9]*) die 'time limits must be positive integers' ;; esac
    [ "$seconds" -gt 0 ] 2>/dev/null && [ "$seconds" -le 2147483647 ] 2>/dev/null || die 'time limit is out of range'
done
for percent in "$FULLNESS" "$CAPACITY_GAP"; do
    case "$percent" in ''|*[!0-9]*) die 'capacity thresholds must be integers from 1 to 100' ;; esac
    [ "$percent" -gt 0 ] 2>/dev/null && [ "$percent" -le 100 ] 2>/dev/null ||
        die 'capacity thresholds must be integers from 1 to 100'
done
if [ "$SANITIZE" -eq 1 ] && { [ "$LOGS" -eq 1 ] || [ "$CONFIG" -eq 1 ] || [ "$BOOT_ENV" -eq 1 ] || [ "$DEVICE_TREE" -eq 1 ] || [ "$STORAGE_HEALTH" -eq 1 ]; }; then
    die '--sanitize is incompatible with --logs, --config, --boot-env , --device-tree and --storage-health'
fi
if [ "$BUILD_HOST" -eq 0 ] && { [ -n "$BUILD_DIR$PROJECT_DIR" ] || [ "$BUILD_USAGE" -eq 1 ]; }; then
    die 'build directories and usage require --build-host'
fi
if [ -n "$KAS_CONFIG" ] && [ -z "$PROJECT_DIR" ]; then die '--kas-config requires --project-dir'; fi
if [ "$SANITIZE" -eq 1 ] && { [ -n "$BUILD_DIR$PROJECT_DIR" ] || [ "$BUILD_USAGE" -eq 1 ]; }; then
    die 'private build directories and usage are incompatible with --sanitize'
fi
if [ -n "$BUILD_DIR" ]; then
    case "$BUILD_DIR" in /*) ;; *) BUILD_DIR=./$BUILD_DIR ;; esac
    BUILD_DIR=$(CDPATH='' cd "$BUILD_DIR" && pwd -P) || die 'cannot resolve build directory'
fi
if [ -n "$PROJECT_DIR" ]; then
    case "$PROJECT_DIR" in /*) ;; *) PROJECT_DIR=./$PROJECT_DIR ;; esac
    PROJECT_DIR=$(CDPATH='' cd "$PROJECT_DIR" && pwd -P) || die 'cannot resolve project directory'
fi
for tool in awk cat date mkdir mktemp rm sh tr uname wc; do
    have "$tool" || die "required utility unavailable: $tool"
done
if [ "$ARCHIVE" -eq 1 ]; then
    have tar && have gzip && have chmod || die "--archive requires tar, gzip and chmod"
fi
# Prevent option-like relative paths from reaching external utilities.
[ -n "$OUTPUT" ] || die 'output directory must not be empty'
case "$OUTPUT" in /*) ;; *) OUTPUT=./$OUTPUT ;; esac
mkdir -p "$OUTPUT" || die "cannot create output directory: $OUTPUT"
OUTPUT=$(CDPATH='' cd "$OUTPUT" && pwd -P) || die "cannot access output directory: $OUTPUT"
STAMP=$(date -u '+%Y%m%dT%H%M%SZ') || die "date failed"
if [ "$SANITIZE" -eq 1 ]; then
    host=anonymous
elif host=$(uname -n 2>/dev/null); then
    host=$(printf '%s' "$host" | tr -c 'A-Za-z0-9._-' '_' |
        awk '{sub(/^[._-]+/,""); print substr($0,1,63)}')
else
    host=
fi
prefix=$OUTPUT/inventory.${STAMP}.${host:-unknown-host}
OUT=$prefix
suffix=1
# mkdir reserves the basename across concurrent invocations. Also account
# for archives whose corresponding evidence directories have been moved.
while :; do
    if [ ! -e "$OUT.tar.gz" ] && [ ! -L "$OUT.tar.gz" ]; then
        if mkdir_error=$(mkdir -m 700 "$OUT" 2>&1); then break; fi
        if [ ! -e "$OUT" ] && [ ! -L "$OUT" ]; then
            die "cannot write to output directory $OUTPUT: $mkdir_error"
        fi
    fi
    suffix=$((suffix + 1))
    OUT=$prefix.$suffix
done
MANIFEST=$OUT/manifest.tsv
printf 'path\tstatus\texit_code\tsource\tduration_seconds\tstderr\n' > "$MANIFEST" || die "cannot write manifest"
printf '%s\n' "Inventory collection started: $STAMP" > "$OUT/collection.log" || die "cannot write collection log"
trap 'printf "%s\n" "Interrupted; partial inventory: $OUT" >&2; exit 130' INT
trap 'printf "%s\n" "Terminated; partial inventory: $OUT" >&2; exit 143' TERM
# Probe options using an inert command. Some embedded timeout applets lack -k.
HAVE_TIMEOUT=0
if have timeout; then
    if timeout -k 2 1 sh -c 'exit 0' >/dev/null 2>&1; then HAVE_TIMEOUT=2
    elif timeout 1 sh -c 'exit 0' >/dev/null 2>&1; then HAVE_TIMEOUT=1
    fi
fi
if [ "$HAVE_TIMEOUT" -eq 0 ]; then
    printf '%s\n' 'WARNING: no compatible timeout command. In-flight commands have no deadline.' >> "$OUT/collection.log"
fi

elapsed_clock() {
    # Monotonic uptime avoids deadline errors if the target wall clock jumps.
    if IFS=' ' read -r uptime rest 2>/dev/null < /proc/uptime; then
        case "$uptime" in [0-9]*) printf '%s\n' "${uptime%%.*}"; return ;; esac
    fi
    date +%s
}
COLLECTION_STARTED=$(elapsed_clock)
# Dash, BusyBox ash and Bash support reading the soft file size limit with -S.
# shellcheck disable=SC3045
INHERITED_FSIZE=$(ulimit -S -f 2>/dev/null) || INHERITED_FSIZE=

record() {
    record_source=$4
    case "$record_source" in *[![:print:]]*) record_source=$(printf '%s' "$record_source" | tr -c ' -~' '?') ;; esac
    printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "$record_source" "${5:--}" "${6:--}" >> "$MANIFEST" ||
        die "cannot append manifest; check free space"
    if [ "$2" != ok ] && [ "$2" != empty ]; then
        printf '%s: %s (%s)\n' "$1" "$2" "$record_source" >> "$OUT/collection.log"
    fi
}

diagnostic_status() {
    awk '
        {line=tolower($0)}
        line~/permission denied|operation not permitted|access denied/ {denied=1}
        line~/invalid option|unrecognized option|not supported|unknown option|inappropriate ioctl for device/ ||
            line~/^unsupported attribute / {unsupported=1}
        END {if(denied) print "insufficient_permissions"; else if(unsupported) print "unsupported"}
    ' "$1"
}

dts_complete() {
    awk '
        /^\/dts-v1\/;[[:space:]]*$/ {header=1}
        /^\/[[:space:]]*\{[[:space:]]*$/ {root=1}
        /[^[:space:]]/ {last=$0}
        END {exit !(header && root && last~/^};[[:space:]]*$/)}
    ' "$1"
}

# One command per capture. Preserve partial stdout and stderr separately.
capture() { (
    dest=$1
    shift
    source=
    normal_stderr=no
    partial_output=no
    tabular=no
    check_diagnostics=no
    lvm=no
    dts=no
    while [ "$#" -gt 0 ]; do
        case "$1" in
            --source) source=$2; shift 2 ;;
            --stderr-output) normal_stderr=yes; shift ;;
            --partial-output) partial_output=yes; shift ;;
            --table) tabular=yes; shift ;;
            --check-diagnostics) check_diagnostics=yes; shift ;;
            --lvm-report) lvm=yes; check_diagnostics=yes; shift ;;
            --dts) dts=yes; shift ;;
            *) break ;;
        esac
    done
    source=${source:-$*}
    if ! have "$1"; then
        record "$dest" missing_command - "$source"
        exit 0
    fi
    mkdir -p "$OUT/${dest%/*}" || die "cannot create evidence subdirectory"
    started=$(elapsed_clock)
    limit=$((DEADLINE - (started - COLLECTION_STARTED)))
    if [ "$limit" -le 0 ]; then
        record "$dest" omitted - "$source (overall collection budget exhausted)"
        exit 0
    fi
    [ "$limit" -le "$TIMEOUT" ] || limit=$TIMEOUT
    (
        # Lower only the child soft limit. Preserve a smaller inherited limit.
        # shellcheck disable=SC3045
        case "$INHERITED_FSIZE" in
            unlimited|'') ulimit -S -f 8192 2>/dev/null || : ;;
            *) if [ "$INHERITED_FSIZE" -gt 8192 ]; then ulimit -S -f 8192 2>/dev/null || :; fi ;;
        esac
        case "$HAVE_TIMEOUT" in
            2) exec timeout -k 2 "$limit" "$@" ;;
            1) exec timeout "$limit" "$@" ;;
            *) exec "$@" ;;
        esac
    ) > "$OUT/$dest" 2> "$OUT/$dest.stderr"
    rc=$?
    finished=$(elapsed_clock)
    duration=$((finished - started))
    [ "$duration" -ge 0 ] || duration=0
    stderr=$dest.stderr
    if [ ! -s "$OUT/$stderr" ]; then
        rm -f "$OUT/$stderr"
        stderr=-
    fi
    status=command_failure
    case "$rc" in
        0) if [ "$stderr" != - ] && [ "$normal_stderr" = no ]; then status=warning
           elif [ -s "$OUT/$dest" ] || [ "$stderr" != - ]; then status=ok
           else status=empty
           fi ;;
        79) if [ -s "$OUT/$dest" ]; then status=partial; fi ;;
        77) status=insufficient_permissions ;;
        78) status=unsupported ;;
        153) status=truncated ;;
        124|137|143)
            if [ "$HAVE_TIMEOUT" -ne 0 ] && { [ "$rc" -eq 124 ] || [ "$duration" -ge "$limit" ]; }; then status=timeout; fi ;;
    esac
    if [ "$status" != timeout ] && [ "$status" != truncated ]; then
        # The file cap is 4 MiB on POSIX shells and 8 MiB on some implementations.
        for file in "$OUT/$dest" "$OUT/$stderr"; do
            [ -f "$file" ] || continue
            bytes=$(wc -c < "$file")
            case "$bytes" in 4194304|8388608) status=truncated ;; esac
        done
    fi
    if [ "$stderr" != - ] &&
        { [ "$status" = command_failure ] || { [ "$check_diagnostics" = yes ] && [ "$status" = warning ]; }; }; then
        diagnostic=$(diagnostic_status "$OUT/$stderr")
        status=${diagnostic:-$status}
    fi
    has_data=no
    if [ -s "$OUT/$dest" ]; then
        if [ "$tabular" = no ] || awk 'NR==2 {yes=1; exit} END {exit !yes}' "$OUT/$dest"; then
            has_data=yes
        fi
    fi
    if [ "$tabular" = yes ] && [ "$has_data" = no ]; then
        case "$status" in
            ok) status=empty ;;
            partial) status=command_failure ;;
        esac
    fi
    if [ "$lvm" = yes ] && [ "$status" != timeout ] && [ "$status" != truncated ]; then
        if awk 'NF && !(++nonempty==1 && (($1=="PV" && $2=="VG") ||
            ($1=="VG" && ($2=="VSize" || $2=="LV")))) {rows=1} END {exit !rows}' "$OUT/$dest"; then
            case "$status" in command_failure|insufficient_permissions|unsupported) status=partial ;; esac
        elif [ "$status" = ok ]; then
            status=empty
        fi
    fi
    if [ "$dts" = yes ] && [ "$status" != timeout ] && [ "$status" != truncated ]; then
        if [ -s "$OUT/$dest" ]; then
            if [ "$rc" -ne 0 ] || ! dts_complete "$OUT/$dest"; then status=partial; fi
        elif [ "$rc" -eq 0 ]; then
            status=command_failure
        fi
    fi
    if [ "$partial_output" = yes ] && [ "$has_data" = yes ]; then
        case "$status" in
            command_failure|insufficient_permissions|unsupported) status=partial ;;
            warning) if [ "$check_diagnostics" = no ]; then status=partial; fi ;;
        esac
    fi
    record "$dest" "$status" "$rc" "$source" "$duration" "$stderr"
) || die "capture infrastructure failed"; }

missing_path() {
    path_parent=${2%/*}
    while [ "$path_parent" != "" ] && [ ! -d "$path_parent" ]; do
        path_parent=${path_parent%/*}
    done
    if [ -e "$2" ] || { [ -n "$path_parent" ] && [ ! -x "$path_parent" ]; }; then
        record "$1" insufficient_permissions - "$2"
    else
        record "$1" missing_file - "$2"
    fi
}
readfile() {
    if [ -r "$2" ]; then capture "$1" cat "$2"; else missing_path "$1" "$2"; fi
}

# Read each selected text attribute once and attach its path to any diagnostic.
SYSFS_ATTRIBUTES='
    attribute() {
        path=$1 label=$2 field=$3
        [ -f "$path" ] || return 0
        if [ ! -r "$path" ]; then
            printf "Permission denied: %s\n" "$path" >&2
        elif value=$(cat "$path" 2>&1); then
            printf "%s\n" "$value" |
                awk -v label="$label" -v field="$field" '"'"'{gsub(/[[:cntrl:]]/,"?"); print label "\t" field "\t" $0}'"'"'
        else
            case "$value" in
                *"Invalid argument"*|*"Not supported"*|*"Operation not supported"*)
                    printf "Unsupported attribute %s: %s\n" "$path" "$value" >&2 ;;
                *) printf "Cannot read attribute %s: %s\n" "$path" "$value" >&2 ;;
            esac
            failed=1
        fi
    }
'
omit() { record "$1" omitted - "$2"; }
na() { record "$1" not_applicable - "$2"; }
dtstring() {
    if [ -r "$2" ]; then
        capture "$1" --source "$2 (NUL-delimited strings)" sh -c 'tr "\000" "\n" < "$1"' sh "$2"
    else
        missing_path "$1" "$2"
    fi
}
# Avoid command-line secrets, per-board serials and network/user identifiers
# in reduced mode by omitting entire sources rather than claiming regex
# redaction is sufficient. CPU info can contain a board serial.
sensitive() {
    dest=$1
    shift
    if [ "$SANITIZE" -eq 1 ]; then omit "$dest" 'excluded by --sanitize'; else capture "$dest" "$@"; fi
}
sensitive_file() {
    if [ "$SANITIZE" -eq 1 ]; then omit "$1" 'excluded by --sanitize'; else readfile "$1" "$2"; fi
}

release_value() {
    [ -r "$OUT/system/os-release.txt" ] || return 0
    awk -v key="$1" 'index($0,key "=")==1 {
        v=substr($0,length(key)+2); sub(/^["\047]/,"",v); sub(/["\047]$/,"",v)
        gsub(/[^ -~]/,"?",v); print substr(v,1,300); exit
    }' "$OUT/system/os-release.txt"
}
collect_debian() {
    capture software/dpkg-audit.txt dpkg --audit
    capture software/native-architecture.txt dpkg --print-architecture
    capture software/foreign-architectures.txt dpkg --print-foreign-architectures
    capture software/holds.txt dpkg --get-selections
    if [ -r "$OUT/software/holds.txt" ]; then
        capture software/held-packages.txt --source 'software/holds.txt' awk '$2=="hold" {print $1}' "$OUT/software/holds.txt"
    fi
    if [ -r "$OUT/software/dpkg.txt" ]; then
        capture_package_state
        if have dpkg-query && [ -n "$KREL" ]; then
            capture software/running-kernel-owners.tsv --source 'DPKG file-list ownership of the running image and module directory' sh -c '
                for file in "/boot/vmlinuz-$1" "/boot/Image-$1" "/boot/zImage-$1" "/lib/modules/$1" "/usr/lib/modules/$1"; do
                    [ -e "$file" ] || continue
                    if owner=$(dpkg-query -S "$file" 2>/dev/null); then
                        printf "%s\t%s\n" "$file" "$owner"
                    else
                        printf "%s\t%s\n" "$file" "unattributed"
                    fi
                done
                exit 0' sh "$KREL"
        fi
        capture software/bootloader-packages.tsv --source 'installed bootloader package versions' awk -F '\t' '
            substr($4,2,1)=="i" && $1~/^(grub|u-boot|barebox|systemd-boot)([-.]|$)/ {print}
        ' "$OUT/software/dpkg.txt"
        capture software/dpkg-abnormal.tsv --source 'dpkg status flags: unpacked, triggers, other' awk -F '\t' '
            BEGIN {OFS=FS; print "category","package","version","architecture","status"}
            {state=substr($4,2,1); error=substr($4,3,1)
             if(state=="U") type="unpacked"
             else if(state=="W" || state=="t") type="pending_trigger"
            else if(state=="F") type="half_configured"
             else if(error!=" " || (state!="i" && state!="c" && state!="n") || (state!="i" && $4~/^[ih]/)) type="other"
             else next
             print type,$0}
        ' "$OUT/software/dpkg.txt"
        capture software/kernel-packages.tsv --source 'installed Debian kernel-related package names and package versions' awk -F '\t' -v running="$KREL" '
            BEGIN {OFS=FS; print "package","package_version","arch","release_match_by_package_name"}
            substr($4,2,1)=="i" && $1~/^(linux-(image|modules|headers|kbuild)|kernel-(image|modules|headers))/ {
                print $1,$2,$3,(index($1,running)>0 && running!=""?"running_release_in_name":"different_or_unspecified")
            }' "$OUT/software/dpkg.txt"
    fi
    capture software/manual-packages.txt apt-mark showmanual
    capture software/automatic-packages.txt apt-mark showauto
    capture software/alternatives.txt update-alternatives --get-selections
    capture software/diversions.txt dpkg-divert --list
    sensitive software/stat-overrides.txt dpkg-statoverride --list
    if [ -r /var/cache/debconf/templates.dat ]; then
        capture software/debconf-templates.tsv --source '/var/cache/debconf/templates.dat (names and types only)' awk '
            /^Name: / {name=$2} /^Type: / && name!="" {print name "\t" $2; name=""}
        ' /var/cache/debconf/templates.dat
    else
        missing_path software/debconf-templates.tsv /var/cache/debconf/templates.dat
    fi
    if [ "$SANITIZE" -eq 1 ]; then
        omit software/modified-conffiles.tsv 'excluded by --sanitize'
        omit software/apt-sources.txt 'repository addresses excluded by --sanitize'
        omit software/apt-policy.txt 'repository addresses excluded by --sanitize'
        omit software/package-origins.tsv 'repository addresses excluded by --sanitize'
        return
    fi
    if ! have dpkg-query; then
        record software/modified-conffiles.tsv missing_command - dpkg-query
    else
        capture software/modified-conffiles.tsv --source 'dpkg conffile MD5 records compared with local regular files' sh -c '
            command -v md5sum >/dev/null || exit 78
            dpkg-query -W '"'"'-f=${Conffiles}\n'"'"' | awk '"'"'
                NF>=2 && $1~/^\// && $2~/^[a-f0-9]+$/ && length($2)==32 {print $2 "\t" $1}
            '"'"' | while IFS="$(printf "\t")" read -r expected file; do
                if [ ! -e "$file" ]; then result=missing
                elif [ ! -r "$file" ]; then result=unreadable
                elif [ ! -f "$file" ] || [ -L "$file" ]; then result=non_regular_or_symlink
                elif checksum=$(md5sum < "$file"); then
                    [ "${checksum%% *}" != "$expected" ] || continue
                    result=modified
                else result=checksum_failed
                fi
                printf "%s\t%s\n" "$result" "$file"
            done'
    fi
    collect_apt
}

collect_apt() {
    capture software/apt-sources.txt --source 'standard APT .list and .sources fields; URI credentials stripped' sh -c '
        for file in /etc/apt/sources.list /etc/apt/sources.list.d/*.list /etc/apt/sources.list.d/*.sources; do
            [ -e "$file" ] || continue
            if [ ! -r "$file" ]; then printf "Permission denied: %s\n" "$file" >&2; continue; fi
            printf "\n[%s]\n" "$file"
            awk '"'"'
                function clean() {
                    gsub(/:\/\/[^\/ \t@]+@/,"://")
                    gsub(/[?#][^ \t]*/,"")
                    sub(/[ \t]+#.*/,"")
                }
                /^[ \t]*(deb|deb-src)[ \t]/ {
                    clean(); signing=$0
                    if(match(signing,/signed-by=[^ \t]+/)) {
                        keyref=substr(signing,RSTART+10,RLENGTH-10); sub(/].*$/,"",keyref); print "Signed-By: " keyref
                    }
                    # Only include the source type, URI, suite and components.
                    sub(/\[[^]]*\][ \t]*/,""); print; next
                }
                /^[^ \t]/ {field=tolower($1); inline=0}
                field=="signed-by:" && /BEGIN PGP PUBLIC KEY BLOCK/ {print "Signed-By: inline public key"; inline=1; next}
                field=="signed-by:" && inline {next}
                field~/^(types|uris|suites|components|architectures|signed-by|enabled|trusted|check-valid-until):$/ {clean(); print}
                /^$/ {field=""; print ""}
            '"'"' "$file"
        done'
    capture software/apt-preferences.txt --source 'standard APT preferences (pin directives only)' sh -c '
        for file in /etc/apt/preferences /etc/apt/preferences.d/*; do
            [ -f "$file" ] || continue
            printf "\n[%s]\n" "$file"
            awk '"'"'/^(Package|Pin|Pin-Priority):/ {gsub(/:\/\/[^\/ \t@]+@/,"://"); gsub(/[?#][^ \t]*/,""); print}'"'"' "$file"
        done'
    capture software/apt-configuration.txt --source 'apt-config dump (selected paths and safe scalar settings)' sh -c '
        command -v apt-config >/dev/null || exit 78
        { apt-config dump; printf "INVENTORY_EXIT %s\n" "$?"; } |
        awk '"'"'
            /^INVENTORY_EXIT / {exit $2}
            /^Dir::Etc::(sourcelist|sourceparts|preferences|preferencesparts|trusted|trustedparts) / {print}
            /^(APT::(Default-Release|Architecture|Install-Recommends|Install-Suggests)|Acquire::(Check-Valid-Until|AllowInsecureRepositories)|APT::Periodic::[A-Za-z-]+|Unattended-Upgrade::(Allowed-Origins|Origins-Pattern)(::)?) / &&
                 $0~/ "[A-Za-z0-9 _.,:=!+{}$()\/-]*";$/ {print}
        '"'"''
    capture software/apt-indexes.tsv --source '/var/lib/apt/lists file names, byte sizes and modification times' sh -c '
        [ -d /var/lib/apt/lists ] || exit 78
        command -v stat >/dev/null || exit 78
        for file in /var/lib/apt/lists/*; do
            [ -f "$file" ] && [ "${file##*/}" != lock ] || continue
            printf "%s\t" "${file##*/}"; stat -c "%s %Y" "$file" || exit
        done'
    if have apt-cache; then
        capture software/apt-policy.txt --source 'apt-cache policy (local cache only, writes disabled)' sh -c '
            { apt-cache -o Dir::Cache::pkgcache= -o Dir::Cache::srcpkgcache= policy; printf "INVENTORY_EXIT %s\n" "$?"; } |
            awk '"'"'/^INVENTORY_EXIT / {exit $2} {gsub(/:\/\/[^\/ \t@]+@/,"://"); gsub(/[?#][^ \t]*/,""); print}'"'"''
        if [ -r "$OUT/software/dpkg.txt" ]; then
            capture software/apt-installed-policy.txt --source 'apt-cache policy for installed name:architecture (local cache)' sh -c '
                command -v xargs >/dev/null || exit 78
                awk -F "\t" '"'"'substr($4,2,1)=="i" && $1~/^[a-z0-9+.-]+$/ && $3~/^[a-z0-9-]+$/ {print $1 ":" $3}'"'"' "$1" |
                    { xargs -n 500 apt-cache -o Dir::Cache::pkgcache= -o Dir::Cache::srcpkgcache= policy
                      printf "INVENTORY_EXIT %s\n" "$?"; } |
                    awk '"'"'/^INVENTORY_EXIT / {exit $2} {gsub(/:\/\/[^\/ \t@]+@/,"://"); gsub(/[?#][^ \t]*/,""); print}'"'"'
                ' sh "$OUT/software/dpkg.txt"
            if [ -s "$OUT/software/apt-policy.txt" ] && [ -s "$OUT/software/apt-installed-policy.txt" ]; then
                collect_origins
            fi
        fi
    else
        record software/apt-policy.txt missing_command - apt-cache
    fi
    collect_signing
    if [ "$LOGS" -eq 1 ]; then
        for logfile in apt/history apt/term dpkg unattended-upgrades/unattended-upgrades; do
            suffix=$(printf '%s' "$logfile" | tr / -)
            if [ -r "/var/log/$logfile.log" ]; then
                capture "logs/$suffix.txt" tail -n 500 "/var/log/$logfile.log"
            else
                missing_path "logs/$suffix.txt" "/var/log/$logfile.log"
            fi
        done
    else
        omit logs/package-history.txt 'requires --logs'
    fi
}

collect_origins() {
    capture_package_origins
    capture software/vendor-details.txt --source 'installed dependencies and descriptions for vendor cache matches' sh -c '
        command -v xargs >/dev/null || exit 78
        awk -F "\t" '"'"'$4=="vendor" {print $1 ":" $2; n++} END {if(!n) print ""}'"'"' "$1" |
            xargs -n 100 sh -c '"'"'[ "$#" -gt 0 ] || exit 0; dpkg-query -W -f="\${binary:Package}\t\${Depends}\t\${Pre-Depends}\t\${Description}\n" "$@"'"'"' sh
    ' sh "$OUT/software/package-origins.tsv"
    capture software/vendor-files.txt --source 'dpkg installed file lists for vendor cache matches' sh -c '
        awk -F "\t" '"'"'$4=="vendor" {print $1 ":" $2}'"'"' "$1" | while IFS= read -r package; do
            printf "\n[%s]\n" "$package"
            dpkg-query -L "$package" || exit
        done' sh "$OUT/software/package-origins.tsv"
}
collect_signing() {
    if ! have gpg; then record software/apt-key-fingerprints.tsv missing_command - gpg; return; fi
    # Use a private throwaway GnuPG home, avoiding the user's keyrings.
    gpg_home=$(mktemp -d "$OUT/.gpg.XXXXXX") || die 'cannot create temporary GnuPG home'
    capture software/apt-key-fingerprints.tsv --source 'APT public keyring fingerprints, including inline deb822 keys' sh -c '
        fingerprints() {
            { gpg --no-options --homedir "$1" --batch --no-autostart --with-colons --with-fingerprint \
                    --show-keys "$2"; printf "INVENTORY_EXIT:%s\n" "$?"; } |
                awk -F : -v label="$3" '"'"'
                    $1=="INVENTORY_EXIT" {exit $2}
                    $1=="pub" || $1=="sub" {kind=$1}
                    $1=="sec" || $1=="ssb" {kind=""}
                    $1=="fpr" && kind!="" {print label "\t" kind "\t" $10; kind=""}
                '"'"'
        }
        failed=0
        for file in /etc/apt/trusted.gpg /etc/apt/trusted.gpg.d/*.gpg /etc/apt/trusted.gpg.d/*.asc \
            /usr/share/keyrings/*.gpg /usr/share/keyrings/*.asc /etc/apt/keyrings/*.gpg /etc/apt/keyrings/*.asc; do
            [ -f "$file" ] || continue
            fingerprints "$1" "$file" "$file" || failed=1
        done
        for file in /etc/apt/sources.list.d/*.sources; do
            [ -r "$file" ] || continue
            awk '"'"'
                /^[ \t]+-----BEGIN PGP PUBLIC KEY BLOCK-----/ {key=1}
                key { sub(/^[ \t]+/,""); if($0==".") $0=""; print }
                /-----END PGP PUBLIC KEY BLOCK-----/ {key=0}
            '"'"' "$file" | { IFS= read -r first || exit 0; { printf "%s\n" "$first"; cat; } |
                fingerprints "$1" - "$file (inline)"; } || failed=1
        done
        exit "$failed"
    ' sh "$gpg_home"
    rm -rf "$gpg_home"
}

# These transformations consume saved evidence. Tests replay the same functions.
capture_package_origins() {
    capture software/package-origins.tsv --source 'installed version versus cached APT origin metadata (inference only)' awk -F '\t' \
        -v vendor="$OS_ID" -v vendor_name="$(release_value NAME)" \
        -v native="$(cat "$OUT/software/native-architecture.txt" 2>/dev/null)" -v sources="$OUT/software/apt-sources.txt" '
        function vendor_match(field) {return field!="" && (field==tolower(vendor) || field==tolower(vendor_name))}
        function index_key(line) {sub(/^[ ]*-?[0-9]+[ ]+/,"",line); return line}
        function repository(url) {sub(/\/+$/,"",url); return url}
        function configured_vendor(   i,n,uri) {
            if(signed) {
                n=split(uris,uri,/[[:space:]]+/)
                for(i=1;i<=n;i++) if(uri[i]!="") vendor_repository[repository(uri[i])]=1
            }
            signed=0; uris=""
        }
        BEGIN {
            OFS=FS
            print "package","architecture","installed_version","classification","cache_matches"
            if(vendor!="" && vendor!="debian") {
                while((getline line < sources)>0) {
                    if(line~/^\[/ || line~/^[[:space:]]*$/) configured_vendor()
                    else if(tolower(line)~/^uris:/) {
                        sub(/^[^:]+:[[:space:]]*/,"",line); uris=uris " " line
                    } else if(tolower(line)~/^signed-by:/) {
                        n=split(tolower(line),refs,/[[:space:],]+/)
                        for(i=2;i<=n;i++) {
                            name=refs[i]; sub(/^.*\//,"",name)
                            if(refs[i]~/^\// && (name==tolower(vendor) ".gpg" || index(name,tolower(vendor) "-")==1)) signed=1
                        }
                    } else if(line~/^deb(-src)?[[:space:]]+/) {
                        split(line,fields,/[[:space:]]+/); uris=fields[2]; configured_vendor()
                    }
                }
                configured_vendor()
                close(sources)
            }
        }
        FILENAME==ARGV[1] {
            if ($0~/^ [ ]*-?[0-9]+ /) key=index_key($0)
            if ($0~/^[ ]+release / && key!="") {
                n=split($0, fields,",")
                for(i=1;i<=n;i++) {
                    sub(/^.*release /,"",fields[i])
                    if(fields[i]~/^o=/) origin[key]=substr(fields[i],3)
                    if(fields[i]~/^l=/) label[key]=substr(fields[i],3)
                }
            }
            next
        }
        FILENAME==ARGV[2] {
            if(substr($4,2,1)!="i") next
            packages[$1 ":" $3]=$2
            if ($3==native) {alt[$1]=$1 ":" $3; native_seen[$1]=1}
            else if (!($1 in alt)) alt[$1]=$1 ":" $3
            else if (!($1 in native_seen)) alt[$1]="!"
            next
        }
        /^[^ ]+:$/ {
            p=$0; sub(/:$/,"",p); if(p !~ /:/) p=alt[p]; matching=0; next
        }
        /^ [ ]*\*\*\* / {
            line=$0; sub(/^ +/,"",line); split(line, words, / +/)
            matching=(p in packages && words[2]==packages[p]); next
        }
        /^     [^ ]/ {
            line=$0; sub(/^ +/,"",line); split(line, words, / +/)
            matching=(p in packages && words[1]==packages[p]); next
        }
        matching && /^      [ ]*-?[0-9]/ {
            key=index_key($0)
            if(key !~ /^(https?|ftp|file|cdrom|mirror[^:]*):/ && key !~ / Packages$/) next
            o=tolower(origin[key]); l=tolower(label[key])
            split(key,repo_fields,/[[:space:]]+/); uri=repository(repo_fields[1])
            priority=$0; sub(/^ +/,"",priority); sub(/ .*/,"",priority)
            if (o=="debian") kind="base_debian"
            else if (vendor!="debian" && vendor!="" &&
                     (vendor_match(o) || vendor_match(l) || uri in vendor_repository)) kind="vendor"
            else if (key~/^file:/) kind="local_repository"
            else if (o!="") kind="third_party"
            else kind="unknown_repository"
            if(!(p in group)) group[p]=kind
            else if(group[p]!=kind) group[p]="multiple_origins"
            matches[p]=matches[p] (matches[p]?" | ":"") (origin[key]!=""?origin[key] " @ ":"") key " [priority " priority "]"
        }
        END {
            for(p in packages) {
                split(p,a,":"); print a[1],a[2],packages[p],(p in group?group[p]:"unknown_or_local"),matches[p]
            }
        }
    ' "$OUT/software/apt-policy.txt" "$OUT/software/dpkg.txt" "$OUT/software/apt-installed-policy.txt"
}

capture_mount_layout() {
    capture storage/mount-layout.tsv --table --source 'storage/mounts.txt' awk '
        BEGIN {OFS="\t"; print "mount","device","filesystem","source","access","persistence","root","mount_options","super_options"}
        {
            for(i=7;i<=NF && $i!="-";i++) {}
            if(i+3>NF) next
            fs=$(i+1); source=$(i+2)
            if (fs~/^(tmpfs|ramfs|devtmpfs|hugetlbfs)$/ || source~/^\/dev\/(ram|zram)/) persistence="volatile"
            else if (fs=="overlay") persistence="depends_on_upper_layer"
            else if (fs~/^(nfs4?|cifs|smb3|9p|ceph|sshfs|fuse[.]sshfs|afs|davfs)$/) persistence="remote"
            else if (fs~/^(proc|sysfs|cgroup2?|devpts|debugfs|securityfs|tracefs|configfs|bpf|mqueue|fusectl|pstore|efivarfs|autofs)$/) persistence="virtual"
            else if (source~/^\/dev\/loop/) persistence="depends_on_backing_file"
            else if (source~/^\/dev\// || fs~/^(ubifs|jffs2|zfs)$/) persistence="persistent_backing"
            else persistence="unknown"
            access=($6~/^ro(,|$)/ || $(i+3)~/^ro(,|$)/)?"read_only":"writable"
            print $5,$3,fs,source,access,persistence,$4,$6,$(i+3)
        }
    ' "$OUT/storage/mounts.txt"
}

capture_build_identity() {
    capture system/build-identification.tsv --source 'OS release, explicit build markers and kernel build provenance' awk -v root="$OUT" '
        function clean(v) {
            sub(/^[[:space:]]*/,"",v); sub(/[[:space:]]*$/,"",v)
            sub(/^["\047]/,"",v); sub(/["\047]$/,"",v)
            gsub(/[^ -~]/,"?",v); return substr(v,1,300)
        }
        function read_fields(file, fields, line, i) {
            while ((getline line < (root "/" file))>0) {
                sub(/^[^=]*\t/,"",line); i=index(line,"=")
                if(i) fields[clean(substr(line,1,i-1))]=clean(substr(line,i+1))
            }
            close(root "/" file)
        }
        function emit(key,value,confidence,source) {
            print key,(value!=""?value:"unknown"),confidence,source
        }
        BEGIN {
            OFS="\t"; print "field","value","confidence","evidence"
            read_fields("system/os-release.txt",os)
            read_fields("system/build.txt",build)
            read_fields("yocto/build.tsv",published)
            if(os["CPE_NAME"]~/^cpe:\/o:(openembedded|yoctoproject|yocto):/ ||
                os["CPE_NAME"]~/^cpe:2[.]3:o:(openembedded|yoctoproject|yocto):/) {
                family="openembedded"; confidence="direct"; source="system/os-release.txt (CPE_NAME)"
            }
            if(family=="" && (" " os["ID"] " " os["ID_LIKE"] " ")~/ (poky|openembedded|oe|yocto) /) {
                family="openembedded"; confidence="direct"; source="system/os-release.txt (ID or ID_LIKE)"
            }
            count=split("yocto-version oe-release openembedded-release poky-release",names," ")
            for(i=1;i<=count;i++) {
                file="system/" names[i] ".txt"
                if((getline line < (root "/" file))>0) {
                    if(family=="") {family="openembedded"; confidence="direct"; source=file}
                    if(names[i]=="yocto-version") {
                        release=clean(line); sub(/^YOCTO_VERSION=/,"",release)
                        release=clean(release); release_source=file
                    }
                }
                close(root "/" file)
            }
            if(family=="" && build["DISTRO"]!="" && (build["MACHINE"]!="" || build["IMAGE_BASENAME"]!="")) {
                family="openembedded"; confidence="inferred"; source="system/build.txt (build variables)"
            }
            if(family=="") {
                file="system/kernel-build-markers.tsv"
                while((getline line < (root "/" file))>0) if(line=="openembedded_builder") {
                    family="openembedded"; confidence="inferred"; source=file
                }
                close(root "/" file)
            }
            if(family=="") {
                file="kernel/version.txt"
                if((getline line < (root "/" file))>0 && line~/\(oe-user@oe-host\)/) {
                    family="openembedded"; confidence="inferred"; source=file
                }
                close(root "/" file)
            }
            if(family=="") {
                file="yocto/artifacts.tsv"
                while((getline line < (root "/" file))>0) if(line~/^\/(etc|usr\/share|var\/lib|boot)\/buildhistory$/) {
                    family="openembedded"; confidence="inferred"; source=file
                }
                close(root "/" file)
            }
            if(release=="" && build["YOCTO_VERSION"]!="") {release=build["YOCTO_VERSION"]; release_source="system/build.txt"}
            if(release=="" && published["YOCTO_VERSION"]!="") {release=published["YOCTO_VERSION"]; release_source="yocto/build.tsv"}
            if(family=="") {confidence="unknown"; source="-"}
            emit("build_system",family,confidence,source)
            emit("build_system_release",release,(release!=""?"direct":"unknown"),(release_source!=""?release_source:"-"))
            value=os["BUILD_ID"]; source="system/os-release.txt"
            if(value=="") {value=build["BUILD_ID"]; source="system/build.txt"}
            if(value=="") value=build["BUILDNAME"]
            if(value=="") {value=published["BUILD_ID"]; source="yocto/build.tsv"}
            emit("image_build_identity",value,(value!=""?"direct":"unknown"),(value!=""?source:"-"))
            value=build["BUILD_TIMESTAMP"]; if(value=="") value=build["DATETIME"]; if(value=="") value=build["TIMESTAMP"]
            source="system/build.txt"
            if(value=="") {value=published["BUILD_TIMESTAMP"]; source="yocto/build.tsv"}
            if(value=="") value=published["DATETIME"]
            if(value=="") value=published["TIMESTAMP"]
            emit("image_build_timestamp",value,(value!=""?"direct":"unknown"),(value!=""?source:"-"))
        }
    ' /dev/null
}

capture_effective_dt() {
    capture devicetree/effective-status.tsv --source 'devicetree/nodes.tsv (including unavailable ancestors)' awk -F '\t' '
        BEGIN {OFS=FS; print "node","own_status","effective_status","unavailable_ancestor"}
        NF>=2 && ($1=="" || $1~/^\//) {path=($1==""?"/":$1); paths[++n]=path; status[path]=$2}
        END {
            for(i=1;i<=n;i++) {
                path=paths[i]; parent=path; blocked="-"; own=status[path]
                while(parent!="/") {
                    sub(/\/[^\/]+$/,"",parent); if(parent=="") parent="/"
                    if(parent in status && status[parent]!~/^(okay_default|okay|ok)$/) {blocked=parent; break}
                }
                if(own=="disabled") state="disabled_explicit"
                else if(blocked!="-") state="disabled_by_ancestor"
                else if(own=="okay_default") state="enabled_default"
                else if(own=="okay" || own=="ok") state="enabled_explicit"
                else state="unavailable_other"
                print path,own,state,blocked
            }
        }
    ' "$OUT/devicetree/nodes.tsv"
}

capture_filesystem_usage() {
    # Query known local filesystems and batch df so one inaccessible mount
    # cannot prevent usable rows from being reported for other targets.
    for spec in filesystem-usage:-kP filesystem-inodes:-iP; do
        kind=${spec%:*}
        option=${spec#*:}
        capture "storage/$kind.txt" --table --partial-output --source "df $option for local mounts" sh -c '
            option=$2
            mounts=$(awk -F "\t" '"'"'NR>1 && $1~/^\// && $3~/^(ext[234]|xfs|btrfs|f2fs|vfat|exfat|ntfs3?|tmpfs|devtmpfs|ramfs|overlay|squashfs|erofs|ubifs|jffs2|zfs|bcachefs)$/ &&
                !seen[$1]++ {path=$1; print path}'"'"' "$1") || exit
            set -f
            IFS="$(printf "\n.")"; IFS=${IFS%.}
            set --
            denied=0 missing=0
            for path in $mounts; do
                # Linux escapes spaces, control characters and backslashes
                # as three-digit octal. printf %b needs an initial zero.
                escaped=$(printf "%s" "$path" | sed '"'"'s/\\\([0-7][0-7][0-7]\)/\\0\1/g'"'"')
                path=$(printf "%b." "$escaped"); path=${path%.}
                if [ ! -e "$path" ]; then
                    parent=${path%/*}
                    while [ -n "$parent" ] && [ ! -d "$parent" ]; do parent=${parent%/*}; done
                    if [ ! -x "${parent:-/}" ]; then
                        printf "Permission denied at mount: %s\n" "$path" >&2; denied=1
                    else
                        printf "Mount path no longer available: %s\n" "$path" >&2; missing=1
                    fi
                elif [ -d "$path" ] && [ ! -x "$path" ]; then
                    printf "Permission denied at mount: %s\n" "$path" >&2; denied=1
                else
                    set -- "$@" "$path"
                fi
            done
            if [ "$#" -eq 0 ]; then
                [ "$denied" -eq 0 ] || exit 77
                [ "$missing" -eq 0 ] || exit 1
                exit 0
            fi
            df "$option" "$@"
            rc=$?
            if [ "$rc" -eq 0 ] && [ "$((denied + missing))" -gt 0 ]; then exit 79; fi
            exit "$rc"
        ' sh "$OUT/storage/mount-layout.tsv" "$option"
    done
}

capture_storage_analysis() {
    capture storage/mount-classification.tsv --table --source 'mount layout, partition labels and RAUC slot definitions' awk -F '\t' -v root="$OUT" '
        BEGIN {
            OFS=FS
            print "mount","block_device","filesystem","source","access","persistence","firmware_association","removable"
            file=root "/storage/layout.tsv"
            while((getline line < file)>0) {
                split(line,f,FS); if(f[4]!~/^[0-9]+:[0-9]+$/) continue
                names[f[4]]=f[1]
                if(f[16]~/[-_.][aAbB01]$/) association[f[1]]="slot_label:" f[16]
                else if(tolower(f[15])~/^shared([._-]|$)/ || tolower(f[16])~/^shared([._-]|$)/)
                    association[f[1]]="shared_label"
            }
            close(file)
            file=root "/updates/rauc-config.tsv"
            while((getline line < file)>0) {
                split(line,f,FS)
                if(f[1]~/^slot[.]/ && f[2]=="device" && f[3]~/^\/dev\/[^\/]+$/) {
                    sub(/^\/dev\//,"",f[3]); association[f[3]]=substr(f[1],6)
                }
            }
            close(file)
            file=root "/storage/media.tsv"
            while((getline line < file)>0) {
                split(line,f,FS)
                if(f[2]=="removable") removable[f[1]]=(f[3]==1?"yes":"no")
            }
            close(file)
        }
        NR>1 {
            name=names[$2]; slot=association[name]; rm=removable[name]
            print $1,(name!=""?name:"-"),$3,$4,$5,$6,(slot!=""?slot:"unknown"),(rm!=""?rm:"unknown")
        }
    ' "$OUT/storage/mount-layout.tsv"
    capture storage/overlay-mounts.tsv --table --source 'mount layout and longest matching upper directory mount' awk -F '\t' -v root="$OUT" '
        function canonical(p) {
            gsub(/\\054|\\,/,",",p); gsub(/\\072|\\:/,":",p)
            return p
        }
        function options(s, parts,   i,c,key,value,field,v,n) {
            field=""
            for(i=1;i<=length(s)+1;i++) {
                c=(i>length(s)?",":substr(s,i,1))
                if(c=="\\" && i<length(s)) {field=field c substr(s,++i,1); continue}
                if(c!=",") {field=field c; continue}
                n=index(field,"=")
                if(n>0) parts[substr(field,1,n-1)]=substr(field,n+1)
                field=""
            }
        }
        function backing(p, self,   i,m,best) {
            best=""
            for(i=1;i<=count;i++) {
                m=mounts[i]
                if(m==self || m=="") continue
                if(m=="/" || p==m || index(p,m "/")==1)
                    if(length(m)>=length(best)) best=m
            }
            return best
        }
        BEGIN {
            OFS=FS
            file=root "/storage/mount-classification.tsv"
            while((getline line < file)>0) {
                split(line,f,FS)
                if(f[1]=="mount") continue
                path=canonical(f[1]); mounts[++count]=path
                filesystem[path]=f[3]; persistence[path]=f[6]; slot[path]=f[7]
            }
            close(file)
            print "mount","lowerdir","upperdir","workdir","upper_mount","upper_filesystem","access","upper_persistence","firmware_association","resolved_backing_mount"
        }
        NR>1 && $3=="overlay" {
            parts["lowerdir"]=parts["upperdir"]=parts["workdir"]=""
            options($9,parts)
            path=canonical($1); overlays[++over_count]=path; display[path]=$1
            lower[path]=parts["lowerdir"]; upper[path]=parts["upperdir"]
            work[path]=parts["workdir"]; access[path]=$5; mount_root[path]=canonical($7)
        }
        END {
            for(i=1;i<=over_count;i++) {
                path=overlays[i]; target=canonical(upper[path]); back=""
                if(target!="") back=backing(target,path)
                immediate=back
                for(depth=0;back!="" && filesystem[back]=="overlay" && depth<over_count;depth++) {
                    if(upper[back]=="") break
                    relative=substr(target,length(back)+1)
                    if(mount_root[back]!="/") relative=mount_root[back] relative
                    target=canonical(upper[back]) relative
                    back=backing(target,back)
                }
                mount=(immediate!=""?immediate:"-"); fs=(immediate!=""?filesystem[immediate]:"unknown")
                backing_type=(back!="" && filesystem[back]!="overlay"?persistence[back]:"unknown")
                association=(back!="" && filesystem[back]!="overlay"?slot[back]:"unknown")
                resolved=(back!="" && filesystem[back]!="overlay"?back:"-")
                print display[path],lower[path],upper[path],work[path],mount,fs,access[path],backing_type,association,resolved
            }
        }
    ' "$OUT/storage/mount-layout.tsv"
    if [ -r "$OUT/boot/redundancy.tsv" ]; then
        capture boot/slot-topology.tsv --table --source 'paired partition labels, kernel block sizes and root mount' awk -F '\t' -v root="$OUT" '
            BEGIN {
                OFS=FS
                print "pair","partition","label","capacity_bytes","mounted_as_root","health"
                file=root "/storage/layout.tsv"
                while((getline line < file)>0) {split(line,f,FS); size[f[1]]=f[6]; id[f[1]]=f[4]}
                close(file)
                file=root "/storage/mount-layout.tsv"
                while((getline line < file)>0) {split(line,f,FS); if(f[1]=="/") root_device=f[2]}
                close(file)
            }
            NF>=5 {
                for(i=2;i<=4;i+=2) print $1,$i,$(i+1),size[$i],(id[$i]==root_device?"yes":"no"),"unknown"
            }
        ' "$OUT/boot/redundancy.tsv"
    fi
    capture storage/filesystem-capacity.tsv --table --source 'df capacity and inode reports joined to partition geometry and mountinfo' awk -F '\t' -v root="$OUT" -v fullness="$FULLNESS" -v gap="$CAPACITY_GAP" '
        function df(file, output,   line,items,n,i,p) {
            while((getline line < file)>0) {
                n=split(line,items,/[[:space:]]+/)
                for(i=2;i<n;i++) if(items[i]~/^[0-9]+%$/ && items[i-1]~/^-?[0-9]+$/) break
                if(i>=n || i<5) continue
                p=items[i+1]; while(++i<n) p=p " " items[i+1]
                gsub(/ /,"\\040",p); output[p]=line
            }
            close(file)
        }
        BEGIN {
            OFS=FS
            print "mount","device","filesystem","capacity_bytes","used_bytes","available_bytes","used_percent","available_inodes","reserved_or_unavailable_bytes","partition_bytes","partition_gap_percent","finding","mount_access","capacity_severity","gap_severity","gap_context"
            file=root "/storage/layout.tsv"
            while((getline line < file)>0) {
                split(line,f,FS); name[f[4]]=f[1]
                if(f[3]=="partition") partition[f[4]]=f[6]
            }
            close(file)
            df(root "/storage/filesystem-usage.txt", capacity)
            df(root "/storage/filesystem-inodes.txt", inodes)
        }
        NR>1 && ($1 in capacity) {
            n=split(capacity[$1],items,/[[:space:]]+/)
            for(i=2;i<n && items[i]!~/^[0-9]+%$/;i++) {}
            total=items[i-3]*1024; used=items[i-2]*1024; available=items[i-1]*1024; pct=items[i]+0
            reserved=total-used-available
            if(reserved<0) reserved=0
            part=partition[$2]+0; difference=(part>total && total>0?100*(part-total)/part:0)
            n=split(inodes[$1],items,/[[:space:]]+/); inode="-"
            for(i=3;i<n;i++) if(items[i]~/^[0-9]+%$/) {inode=items[i-1]; break}
            finding=capacity_severity=gap_severity=gap_context="-"
            if($3!="overlay" && $6!="volatile" && $6!="virtual" && $6!="remote") {
                if(pct>=fullness) {
                    finding="near_capacity"
                    if($5=="read_only") capacity_severity="informational"
                    else if($5=="writable") {
                        capacity_severity="warning"
                        if(available<=0 && $6=="persistent_backing") capacity_severity="critical"
                    } else capacity_severity="advisory"
                }
                if(part>0 && difference>=gap) {
                    finding=(finding=="-"?"partition_capacity_gap":finding ",partition_capacity_gap")
                    gap_severity="advisory"
                    gap_context="Filesystem metadata, reserved blocks and df accounting may contribute. Inspect filesystem geometry to determine whether partition space is unused."
                    if($3~/^ext[234]$/ && part<=134217728 && difference<=20) {
                        gap_severity="informational"
                        gap_context="Normal ext filesystem overhead can account for part of this difference on a small partition. Exact geometry is needed to determine any unused space."
                    }
                }
            }
            total=sprintf("%.0f",total); used=sprintf("%.0f",used); available=sprintf("%.0f",available)
            reserved=sprintf("%.0f",reserved); bytes=(part>0?sprintf("%.0f",part):"-")
            print $1,(name[$2]!=""?name[$2]:$4),$3,total,used,available,pct,inode,reserved,bytes,(part>0?sprintf("%.1f",difference):"-"),finding,$5,capacity_severity,gap_severity,gap_context
        }
    ' "$OUT/storage/mount-layout.tsv"
}

collect_storage_media() {
    capture storage/media.tsv --check-diagnostics --partial-output \
        --source 'block device sysfs model, vendor, removable and discard attributes' sh -c "$SYSFS_ATTRIBUTES"'
        for dev in /sys/class/block/*; do
            [ -d "$dev" ] || continue
            for field in removable device/model device/vendor device/manfid queue/logical_block_size queue/physical_block_size                 queue/discard_granularity queue/discard_max_bytes; do
                attribute "$dev/$field" "${dev##*/}" "${field##*/}"
            done
        done
        exit "${failed:-0}"'
    if [ "$SANITIZE" -eq 1 ]; then
        omit storage/lvm-vgs.tsv 'LVM names excluded by --sanitize'
        return
    fi
    if awk -F '\t' '$12=="LVM2_member" {yes=1} END {exit !yes}' "$OUT/storage/layout.tsv" ||
        { [ -r "$OUT/storage/device-mapper.tsv" ] &&
          awk -F '\t' '$2=="uuid" && $3~/^LVM-/ {yes=1} END {exit !yes}' "$OUT/storage/device-mapper.tsv"; }; then
        # --readonly suppresses LVM locking/metadata writes. A private config
        # directory isolates tool caches and the option disables hint use.
        lvm_home=$(mktemp -d "$OUT/.lvm.XXXXXX") || die 'cannot create LVM report workspace'
        for report in pvs vgs lvs; do
            case "$report" in
                pvs) fields=pv_name,vg_name,pv_size,pv_free,pv_pe_count,pv_pe_alloc_count ;;
                vgs) fields=vg_name,vg_size,vg_free,vg_extent_size,vg_extent_count,vg_free_count,pv_count,lv_count ;;
                lvs) fields=vg_name,lv_name,lv_size,lv_attr,segtype,pool_lv,origin,data_percent,metadata_percent,devices ;;
            esac
            source="read-only LVM $report ($fields). Privileged execution may be required"
            if have "$report"; then
                capture "storage/lvm-$report.tsv" --lvm-report --source "$source" env "LVM_SYSTEM_DIR=$lvm_home" \
                    "$report" --readonly --nohints --units b --nosuffix --separator "$(printf '\t')" -o "$fields"
            else
                record "storage/lvm-$report.tsv" missing_command - "$source"
            fi
        done
        rm -rf "$lvm_home"
    else
        na storage/lvm-vgs.tsv 'no cached LVM member or LVM device-mapper UUID'
    fi
    if [ "$STORAGE_HEALTH" -eq 1 ]; then
        for controller in /sys/class/nvme/nvme[0-9]*; do
            [ -c "/dev/${controller##*/}" ] || continue
            capture "storage/${controller##*/}-health.txt" nvme smart-log "/dev/${controller##*/}"
        done
        for disk in /sys/class/block/sd*; do
            [ -d "$disk" ] && [ ! -f "$disk/partition" ] && [ -b "/dev/${disk##*/}" ] || continue
            IFS= read -r size < "$disk/size" || continue
            [ "$size" -gt 0 ] || continue
            capture "storage/${disk##*/}-health.txt" --partial-output smartctl -n standby -i -H -A "/dev/${disk##*/}"
        done
    else
        omit storage/device-health.txt 'direct read-only SMART/NVMe queries require --storage-health'
    fi
}

capture_libc_analysis() {
    capture system/libc-identification.tsv --source 'libc version probe, ELF interpreter and local loader metadata' awk -v root="$OUT" '
        function inspect(file, confident,   line) {
            while((getline line < (root "/" file))>0) {
                if(line~/ld-musl-|^musl libc/) {hint="musl"; evidence=file}
                if(line~/ld-uClibc|uClibc/) {hint="uClibc"; evidence=file}
                if(line~/ld-linux|GNU C Library|GNU libc|glibc/) {hint="glibc"; evidence=file}
                if(confident) {
                    if(line~/^glibc [0-9]/) {family="glibc"; version=line; sub(/^glibc /,"",version)}
                    else if(line~/^(ldd|GNU C Library).* ([0-9]+[.][0-9]+)$/ && line~/GLIBC|GNU libc|GNU C Library/) {
                        family="glibc"; version=line; sub(/^.* /,"",version)
                    } else if(hint=="musl" && line~/^Version [0-9]/) {family="musl"; version=line; sub(/^Version /,"",version)}
                }
            }
            close(root "/" file)
        }
        BEGIN {
            OFS="\t"; print "field","value","confidence","evidence"
            inspect("software/shared-libraries.txt",0)
            inspect("software/library-files.tsv",0)
            inspect("system/elf-interpreter.txt",0)
            inspect("system/libc.txt",1)
            inspect("system/libc.txt.stderr",1)
            if(family!="") {
                print "libc_family",family,"direct","system/libc.txt or stderr"
                print "libc_version",version,"direct","system/libc.txt or stderr"
            } else {
                print "libc_family",(hint!=""?hint:"unknown"),(hint!=""?"inferred":"unknown"),(hint!=""?evidence:"-")
                print "libc_version","unknown","unknown","-"
            }
        }
    ' /dev/null
}

capture_clock_analysis() {
    capture system/clock-assessment.tsv --source 'collection time versus kernel and image build dates' awk -F '\t' -v root="$OUT" -v stamp="$STAMP" '
        function read_first(file,   line) {
            getline line < (root "/" file); close(root "/" file); return line
        }
        function report(key,date,source,   day) {
            if(date=="") return
            day=date; gsub(/-/,"",day); day=substr(day,1,8)
            print key,date,source
            if (day ~ /^[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]$/ && day > substr(stamp,1,8)) {
                print "clock_warning","target collection date precedes " key,source
                conflict=1
            }
        }
        BEGIN {
            OFS=FS; print "field","value","evidence"
            print "target_utc",stamp,"inventory collection start"
            text=read_first("kernel/version.txt")
            if(text=="") text=read_first("system/kernel-build-date.txt")
            if(match(text,/[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]/)) date=substr(text,RSTART,RLENGTH)
            else {
                n=split("Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec",months," ")
                for(i=1;i<=n;i++) month[months[i]]=i
                n=split(text,p,/[[:space:]]+/)
                for(i=1;i+3<=n;i++) {
                    if(p[i] in month && p[i+1]~/^[0-9]+$/ && p[i+2]~/^[0-9][0-9]:/) {
                        year=p[i+3]; if(year!~/^[0-9][0-9][0-9][0-9]$/ && i+4<=n) year=p[i+4]
                        if(year~/^[0-9][0-9][0-9][0-9]$/) date=sprintf("%04d-%02d-%02d",year,month[p[i]],p[i+1])
                    }
                }
            }
            report("kernel_build_date",date,"kernel/version.txt or system/kernel-build-date.txt")
            file=root "/system/build-identification.tsv"
            while((getline line < file)>0) {
                split(line,f,FS)
                if(f[1]=="image_build_timestamp" && f[2]~/^[0-9]/) report("image_build_date",f[2],f[4])
            }
            close(file)
            if(!conflict) print "clock_assessment","no conflicting build date observed","clock-assessment inputs"
        }
    ' /dev/null
}

capture_package_state() {
    capture software/package-state.tsv --source 'software/dpkg.txt (independent status and hold flags)' awk -F '\t' '
        BEGIN {OFS=FS; print "state","count"}
        NF>=4 {
            n++
            state=substr($4,2,1)
            if(state=="i" && substr($4,3,1)==" ") configured++
            else if(state=="U") unpacked++
            else if(state=="F") half_configured++
            else if(state=="W" || state=="t") triggers++
            else if(state=="c" || state=="n") residual++
            else abnormal++
            if(substr($4,1,1)=="h") held++
        }
        END {
            print "database_entries",n+0
            print "fully_installed",configured+0
            print "unpacked",unpacked+0
            print "half_configured",half_configured+0
            print "pending_triggers",triggers+0
            print "held",held+0
            print "residual_or_not_installed",residual+0
            print "other_abnormal",abnormal+0
        }
    ' "$OUT/software/dpkg.txt"
}

capture_rauc_analysis() {
    capture updates/rauc-slots.tsv --table --source 'RAUC configuration and saved structured D-Bus or textual status' awk -F '\t' -v root="$OUT" '
        function remember(slot) {
            if(slot!="" && !(slot in seen)) {seen[slot]=1; names[++slots]=slot}
        }
        function put(slot,key,v,   i) {
            remember(slot)
            if(key=="class") class[slot]=v
            else if(key=="parent") parent[slot]=v
            else if(key=="device") device[slot]=v
            else if(key=="type") type[slot]=v
            else if(key=="bootname") bootname[slot]=v
            else if(key=="state") state[slot]=v
            else if(key=="boot-status") health[slot]=v
            else if(key~/^(installed[.]|bundle[.]|activated[.])/) {
                gsub(/[[:cntrl:]]/,"?",v)
                details[slot]=details[slot] (details[slot]!=""?"; ":"") key "=" v
            }
        }
        function token(   c,value) {
            sub(/^[[:space:]]+/,"",stream)
            if(substr(stream,1,1)!="\"") {
                value=stream; sub(/[[:space:]].*/,"",value); stream=substr(stream,length(value)+1); return value
            }
            stream=substr(stream,2); value=""
            while(length(stream)>0) {
                c=substr(stream,1,1); stream=substr(stream,2)
                if(c=="\"") break
                if(c=="\\" && length(stream)>0) {
                    c=substr(stream,1,1); stream=substr(stream,2)
                    if(c!="\\" && c!="\"") c="\\" c
                }
                value=value c
            }
            return value
        }
        function read_property(path,   line,t) {
            if((getline line < (root "/" path))>0) {stream=line; t=token(); line=(t=="s"?token():"")}
            close(root "/" path); return line
        }
        BEGIN {
            OFS=FS
            print "slot","class","parent","device","type","bootname","runtime_state","booted","activated","health","installation"
            file=root "/updates/rauc-config.tsv"
            while((getline line < file)>0) {
                split(line,f,FS); if(f[1]~/^slot[.]/) put(substr(f[1],6),f[2],f[3])
            }
            close(file)
            booted=read_property("updates/rauc-boot-slot.txt")
            activated=read_property("updates/rauc-primary.txt")
            file=root "/updates/rauc-dbus.txt"
            while((getline line < file)>0) {
                stream=line
                if(token()!="a(sa{sv})") continue
                count=token()+0
                for(i=0;i<count && i<10000;i++) {
                    slot=token(); fields=token()+0; remember(slot)
                    for(j=0;j<fields && j<1000;j++) {
                        key=token(); signature=token()
                        if(signature!~/^(s|o|g|b|y|n|q|i|u|x|t|d)$/) break
                        put(slot,key,token())
                    }
                    if(j<fields) break
                }
            }
            close(file)
            file=root "/updates/rauc-status.txt"
            while((getline line < file)>0) {
                gsub(sprintf("%c",27) "\\[[0-?]*[ -\\/]*[@-~]","",line)
                if(line~/^Booted from:/ && booted=="") {
                    sub(/^Booted from:[[:space:]]*/,"",line); sub(/[[:space:]].*/,"",line); booted=line
                } else if(line~/^Activated:/ && activated=="") {
                    sub(/^Activated:[[:space:]]*/,"",line); sub(/[[:space:]].*/,"",line); activated=line
                } else if(match(line,/\[[A-Za-z0-9_.-]+\][[:space:]]+\(/)) {
                    slot=substr(line,RSTART+1,RLENGTH-2); sub(/\].*/,"",slot); remember(slot); section=""
                    values=line; sub(/^.*\][[:space:]]+\(/,"",values); sub(/\).*$/,"",values)
                    split(values,f,/,[[:space:]]*/); put(slot,"device",f[1]); put(slot,"type",f[2]); put(slot,"state",f[3])
                } else if(line~/^[[:space:]]*boot status:/ && slot!="") {
                    sub(/^[[:space:]]*boot status:[[:space:]]*/,"",line); put(slot,"boot-status",line)
                } else if(line~/^[[:space:]]*bootname:/ && slot!="") {
                    sub(/^[[:space:]]*bootname:[[:space:]]*/,"",line); put(slot,"bootname",line)
                } else if(line~/^[[:space:]]*(bundle|installed|activated):[[:space:]]*$/) {
                    section=line; gsub(/[[:space:]:]/,"",section)
                } else if(line~/^[[:space:]]*(timestamp|version|count|compatible|description|build|hash)[[:space:]]*=/ && slot!="" && section!="") {
                    sub(/^[[:space:]]*/,"",line); p=index(line,"="); put(slot,section "." substr(line,1,p-1),substr(line,p+1))
                }
            }
            close(file)
            for(i=1;i<=slots;i++) {
                slot=names[i]; fallback=slot; sub(/[.][^.]+$/,"",fallback)
                b=(booted==""?"unknown":(booted==slot || booted==bootname[slot]?"yes":"no"))
                a=(activated==""?"unknown":(activated==slot || activated==bootname[slot]?"yes":"no"))
                print slot,(class[slot]!=""?class[slot]:fallback),parent[slot],device[slot],type[slot],bootname[slot],(state[slot]!=""?state[slot]:"unknown"),b,a,(health[slot]!=""?health[slot]:"unknown"),details[slot]
            }
        }
    ' /dev/null
}

collect_clock() {
    capture system/utc.txt date -u '+%Y-%m-%dT%H:%M:%SZ'
    capture system/timezone.txt date '+%Z %z'
    readfile system/uptime.txt /proc/uptime
    capture system/boot-epoch.txt --source '/proc/stat btime' awk '$1=="btime" {print $2}' /proc/stat
    for rtc in /sys/class/rtc/rtc*; do
        [ -d "$rtc" ] || continue
        readfile "system/${rtc##*/}-epoch.txt" "$rtc/since_epoch"
    done
    # timedatectl can activate systemd-timedated. Read the existing service
    # manager and published marker files instead.
    if [ "$INIT_NAME" = systemd ]; then
        capture system/time-services.tsv --source 'systemd status for local time clients' systemctl show             -p Id -p LoadState -p ActiveState -p SubState -p UnitFileState             systemd-timesyncd.service chronyd.service chrony.service ntpd.service ntpsec.service
    fi
    if [ -e /run/systemd/timesync/synchronized ]; then
        capture system/time-sync-marker.txt --source '/run/systemd/timesync/synchronized timestamp'             stat -c '%Y' /run/systemd/timesync/synchronized
    fi
    if [ "$SANITIZE" -eq 0 ]; then
        capture system/time-config-files.txt --source 'time configuration paths; contents excluded' sh -c '
            for file in /etc/ntp.conf /etc/ntpsec/ntp.conf /etc/chrony/chrony.conf /etc/systemd/timesyncd.conf /etc/systemd/timesyncd.conf.d/*.conf; do
                [ -f "$file" ] && printf "%s\n" "$file"
            done
            exit 0'
        capture system/time-sources.tsv --source 'selected NTP server and pool names (authentication and options excluded)' sh -c '
            for file in /etc/ntp.conf /etc/ntpsec/ntp.conf /etc/chrony/chrony.conf /etc/systemd/timesyncd.conf /etc/systemd/timesyncd.conf.d/*.conf; do
                [ -f "$file" ] || continue
                awk -v file="$file" '"'"'
                    /^[[:space:]]*(server|pool|peer)[[:space:]]/ && $2~/^[A-Za-z0-9._:%-]+$/ {print file "\t" $1 "\t" $2}
                    /^[[:space:]]*(FallbackNTP|NTP)[[:space:]]*=/ {
                        sub(/^[[:space:]]*/,""); i=index($0,"="); key=substr($0,1,i-1); value=substr($0,i+1)
                        if(value~/^[A-Za-z0-9._:%[:space:]-]+$/) print file "\t" key "\t" value
                    }
                '"'"' "$file"
            done'
    fi
    capture_clock_analysis
}

capture_custom_updates() {
    if [ -r "$OUT/services/definitions.tsv" ]; then
        capture updates/custom-integration.tsv --source 'unit names, drop-ins and allowlisted executable paths matching update integration terms' awk -F '\t' '
            tolower($2 " " $3)~/(swupdate|hawkbit|rollback|boot[-_.]?confirm|[-_.]ab[-_.]|update[-_.](confirm|reconcile|deadline)|overlay[-_.]ready)/ {print}
        ' "$OUT/services/definitions.tsv"
    fi
}

collect_kas_project() {
    capture build-host/kas-config.tsv --table --partial-output \
        --source 'selected fields from local kas YAML using optional PyYAML' python3 -I -c '
from pathlib import Path
from urllib.parse import urlsplit
import re
import sys

try:
    import yaml
except ImportError:
    sys.exit(78)

root = Path(sys.argv[1])
selected = sys.argv[2]
seen = set()
failed = False

def emit(source, kind, key, value, state="literal"):
    fields = [source, kind, key, value, state]
    print("\t".join(re.sub(r"[\x00-\x1f\x7f]", "?", str(field))[:1000] for field in fields))

def local(base, value):
    try:
        path = (base / value).resolve()
        path.relative_to(root)
        return path
    except (ValueError, OSError, RuntimeError):
        return None

def include_base(path):
    for directory in path.parents:
        if directory != root and root not in directory.parents:
            break
        if (directory / ".git").exists():
            return directory
    return path.parent

def identity(value):
    if "://" in value:
        try:
            parts = urlsplit(value)
            if parts.hostname:
                return parts.scheme + "://" + parts.hostname + parts.path
        except ValueError:
            pass
        return None
    if re.fullmatch(r"[A-Za-z0-9._-]+@[A-Za-z0-9._-]+:[A-Za-z0-9_./-]+", value):
        return value.split("@", 1)[1]
    return value if re.fullmatch(r"[A-Za-z0-9_./-]+", value) else None

def inspect(path, required=False, depth=0):
    global failed
    if path in seen:
        return
    if len(seen) >= 128 or depth > 16:
        emit(path, "config", "-", "local include limit reached", "unavailable")
        failed = True
        return
    seen.add(path)
    if not path.is_file():
        if required:
            emit(path, "config", "-", "local file unavailable", "unavailable")
            failed = True
        return
    try:
        with path.open("rb") as stream:
            content = stream.read(524289)
        if len(content) > 524288:
            raise ValueError()
        data = yaml.safe_load(content)
    except (OSError, ValueError, yaml.YAMLError, RecursionError):
        print(f"Cannot read kas YAML within parser limits: {path}", file=sys.stderr)
        failed = True
        return
    if not isinstance(data, dict):
        return
    header = data.get("header", {})
    if not isinstance(header, dict):
        header = {}
    if not required and "version" not in header and not ("repos" in data and "machine" in data):
        return
    emit(path, "config", "header.version", header.get("version", "-"))
    for key in ("machine", "distro", "target"):
        values = data.get(key, [])
        for value in values if isinstance(values, list) else [values]:
            if isinstance(value, str) and re.fullmatch(r"[A-Za-z0-9_.:+/-]+", value):
                emit(path, "setting", key, value)
    checkouts = {}
    defaults = data.get("defaults", {})
    defaults = defaults.get("repos", {}) if isinstance(defaults, dict) else {}
    repos = data.get("repos", {})
    if isinstance(repos, dict):
        for name, repo in repos.items():
            if not isinstance(name, str) or not re.fullmatch(r"[A-Za-z0-9_.+-]+", name):
                continue
            if repo is None:
                repo = {}
            if not isinstance(repo, dict):
                continue
            if isinstance(repo.get("url"), str):
                url = identity(repo["url"])
                if url:
                    emit(path, "repo_url", name, url)
            for key in ("branch", "tag", "commit", "refspec"):
                value = repo.get(key)
                state = "literal"
                if key not in repo and isinstance(defaults, dict):
                    value, state = defaults.get(key), "inferred"
                if isinstance(value, str) and re.fullmatch(r"[A-Za-z0-9_.+/-]+", value):
                    emit(path, "repo_" + key, name, value, state)
            checkout = repo.get("path", name if repo.get("url") else str(include_base(path)))
            if isinstance(checkout, str):
                checkout = local(root, checkout)
                if checkout and checkout.is_dir():
                    checkouts[name] = checkout
                    emit(path, "repo_path", name, checkout, "resolved")
                else:
                    emit(path, "repo_path", name, "-", "unavailable")
            layers = repo.get("layers", {})
            if isinstance(layers, dict):
                for layer in layers:
                    if isinstance(layer, str) and re.fullmatch(r"[A-Za-z0-9_./-]+", layer):
                        emit(path, "layer", name, layer)
                        if checkout:
                            directory = local(checkout, layer)
                            if directory and (directory / "conf/layer.conf").is_file():
                                emit(path, "layer_path", name, directory, "resolved")
    includes = header.get("includes", [])
    for include in includes if isinstance(includes, list) else []:
        if isinstance(include, str):
            name, base = include, include_base(path)
        elif isinstance(include, dict) and isinstance(include.get("file"), str):
            repo = include.get("repo")
            name = include["file"]
            base = include_base(path) if repo is None else checkouts.get(repo) if isinstance(repo, str) else None
        else:
            continue
        target = local(base, name) if base and "://" not in name else None
        if target and target.is_file():
            emit(path, "include", "-", target, "resolved")
            inspect(target, required=True, depth=depth + 1)
        else:
            emit(path, "include", "-", "include not available within project", "unavailable")

print("source\tkind\tkey\tvalue\tstate")
if selected:
    path = local(root, selected)
    if path is None:
        print("Selected kas file must be within the project", file=sys.stderr)
        sys.exit(1)
    inspect(path, required=True)
else:
    for subdir in ("", "kas", ".kas", "kas-configs", "configs"):
        directory = root / subdir
        if directory.is_symlink() or not directory.is_dir():
            continue
        for candidate in sorted(directory.iterdir()):
            if candidate.suffix in (".yaml", ".yml") and not candidate.is_symlink():
                inspect(candidate)
sys.exit(1 if failed else 0)
' "$PROJECT_DIR" "$KAS_CONFIG"
}

collect_project_git() {
    capture build-host/repository-discovery.tsv --table --partial-output \
        --source 'Git checkout roots and their kas, layer and supplied directory references' sh -c '
        unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT
        tab=$(printf "\t")
        printf "checkout\tsource\tdeclaration\treference\n"
        {
            if [ -n "$1" ]; then
                for dir in "$1" "$1/bitbake" "$1/poky" "$1/openembedded-core" "$1"/meta-*; do
                    [ ! -L "$dir" ] || continue
                    printf "%s\tproject\t%s\t%s\n" "$dir" "$1" "$dir"
                done
            fi
            if [ -n "$2" ]; then
                for dir in "$2" "$2/bitbake" "$2/poky" "$2/openembedded-core" "$2"/meta-*; do
                    [ ! -L "$dir" ] || continue
                    printf "%s\tbuild_directory\t%s\t%s\n" "$dir" "$2" "$dir"
                done
            fi
            if [ -r "$3" ]; then
                awk -F "\t" '"'"'$2=="repo_path" && $5=="resolved" {print $4 "\tkas\t" $1 "\t" $3}'"'"' "$3"
            fi
            if [ -r "$4" ]; then awk '"'"'NR>1'"'"' "$4"; fi
        } | sort -u | while IFS="$tab" read -r path source declaration reference; do
            [ -d "$path" ] || continue
            if ! checkout=$(git -C "$path" rev-parse --show-toplevel 2>&1); then
                case "$checkout" in
                    *"not a git repository"*) ;;
                    *) printf "%s: %s\n" "$path" "$checkout" >&2 ;;
                esac
                continue
            fi
            checkout=$(CDPATH= cd -P "$checkout" && pwd -P) || continue
            printf "%s\t%s\t%s\t%s\n" "$checkout" "$source" "$declaration" "$reference"
        done | sort -u
    ' sh "$PROJECT_DIR" "$BUILD_DIR" "$OUT/build-host/kas-config.tsv" "$OUT/build-host/layer-discovery.tsv"
    capture build-host/project-git.tsv --table --partial-output \
        --source 'local checkout identity and working tree status (read-only Git)' sh -c '
        unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT
        GIT_OPTIONAL_LOCKS=0
        GIT_NO_LAZY_FETCH=1
        GIT_ALLOW_PROTOCOL=
        export GIT_OPTIONAL_LOCKS GIT_NO_LAZY_FETCH GIT_ALLOW_PROTOCOL
        git_at() { git -C "$repo" -c core.fsmonitor=false -c core.hooksPath=/dev/null "$@"; }
        status_at() (
            # A repository can configure external clean/process filters. Disable
            # every configured filter before looking at working tree contents.
            keys=$(git_at config --includes --name-only --get-regexp "^filter\..*\.(clean|process|required)$")
            rc=$?
            [ "$rc" -le 1 ] || return "$rc"
            set -f
            IFS=$(printf "\n."); IFS=${IFS%.}
            for key in $keys; do
                case "$key" in
                    *.required) set -- "$@" -c "$key=false" ;;
                    *) set -- "$@" -c "$key=" ;;
                esac
            done
            git_at "$@" status --porcelain --ignore-submodules=all --untracked-files=normal
        )
        printf "checkout\thead\tbranch\tworking_tree\n"
        [ -r "$1" ] || exit 0
        awk -F "\t" '"'"'NR>1 && !seen[$1]++ {print $1}'"'"' "$1" | while IFS= read -r repo; do
            head=$(git_at rev-parse --verify HEAD) || continue
            branch=$(git_at symbolic-ref --quiet --short HEAD) || branch=detached
            if status=$(status_at); then
                if [ -n "$status" ]; then state=dirty; else state=clean; fi
            else state=unavailable; fi
            printf "%s\t%s\t%s\t%s\n" "$repo" "$head" "$branch" "$state"
        done' sh "$OUT/build-host/repository-discovery.tsv"
}

collect_build_configuration() {
    capture build-host/project-config.tsv --source 'allowlisted static BitBake settings and conventional kas paths' sh -c '
        project=$1; shift
        if [ -n "$project" ]; then
            for file in "$project"/kas.yml "$project"/kas.yaml "$project"/.kas.yml "$project"/.kas.yaml; do
                [ -f "$file" ] && [ ! -L "$file" ] && printf "%s\tconfig_file\n" "$file"
            done
        fi
        for dir do
            [ -n "$dir" ] || continue
            [ ! -L "$dir/conf" ] || continue
            for file in "$dir"/conf/*.conf; do
                [ -f "$file" ] && [ ! -L "$file" ] || continue
                printf "%s\t%s\n" "$file" "config_file"
                awk -v file="$file" '"'"'
                    function show(line) {
                        if(index(line,"${@") || index(line,sprintf("%c",96))) return
                        sub(/[[:space:]]+#.*/,"",line); gsub(/:\/\/[^\/[:space:]@]+@/,"://",line)
                        print file "\t" line
                    }
                    active {
                        line=line " " $0; active=sub(/\\[[:space:]]*$/,"",line)
                        if(!active) show(line)
                        next
                    }
                    /^[[:space:]]*(BBLAYERS|BB_NUMBER_THREADS|PARALLEL_MAKE|DL_DIR|SSTATE_DIR|TMPDIR|DEPLOY_DIR|DEPLOY_DIR_IMAGE|PACKAGE_CLASSES|MACHINE|DISTRO|IMAGE_BASENAME|IMAGE_NAME|IMAGE_FSTYPES|BUILD_ID)[[:space:]]*([?:+.]?=|[?][?]=)/ {
                        line=$0; active=sub(/\\[[:space:]]*$/,"",line)
                        if(!active) show(line)
                    }
                '"'"' "$file"
            done
        done' sh "$PROJECT_DIR" "$BUILD_DIR" "$PROJECT_DIR"
    [ -n "$BUILD_DIR" ] || return 0
    capture build-host/build-settings.tsv --table --source 'static build declarations; only literal TOPDIR paths are expanded' \
        awk -F '\t' -v build="$BUILD_DIR" '
        BEGIN {OFS=FS; print "source","setting","operator","value","state","resolved_value"}
        index($1,build "/conf/")==1 && $2!="config_file" {
            entry=$2; sub(/^[[:space:]]*/,"",entry)
            if(!match(entry,/[?:+.]?\??=/)) next
            key=substr(entry,1,RSTART-1); sub(/[[:space:]]*$/,"",key)
            op=substr(entry,RSTART,RLENGTH)
            value=substr(entry,RSTART+RLENGTH); gsub(/^[[:space:]]+|[[:space:]]+$/,"",value)
            sub(/^["\047]/,"",value); sub(/["\047]$/,"",value)
            state=(value~/\$/?"expression":"literal"); resolved="-"
            if(key~/^(DL_DIR|SSTATE_DIR|TMPDIR|DEPLOY_DIR|DEPLOY_DIR_IMAGE|BBLAYERS)$/) {
                path=value
                if(key=="BBLAYERS") {
                    n=split(path,files,/[[:space:]]+/); path=""; unresolved=0
                    for(i=1;i<=n;i++) {
                        item=files[i]
                        if(item=="") continue
                        if(index(item,"${TOPDIR}/")==1) item=build "/" substr(item,11)
                        if(item~/^\// && item!~/\$/) path=path (path!=""?" ":"") item
                        else unresolved=1
                    }
                    if(path!="") {resolved=path; state=(unresolved?"partially_resolved":"resolved")}
                } else if(op~/^(=|:=|\?=|\?\?=)$/) {
                    if(index(path,"${TOPDIR}/")==1) path=build "/" substr(path,11)
                    if(path~/^\// && path!~/\$/ && path!="/") {resolved=path; state="resolved"}
                }
            }
            print $1,key,op,value,state,resolved
        }' "$OUT/build-host/project-config.tsv"
}

collect_layer_information() {
    capture build-host/layer-discovery.tsv --table --partial-output \
        --source 'canonical layer paths and their kas, BBLAYERS and project references' sh -c '
        tab=$(printf "\t")
        printf "layer\tsource\tdeclaration\treference\n"
        {
            if [ -r "$2" ]; then
                INVENTORY_BUILD_DIR=$4 awk -F "\t" '"'"'$2=="BBLAYERS" {
                    n=split($4,p,/[[:space:]]+/)
                    for(i=1;i<=n;i++) {
                        reference=p[i]
                        if(index(p[i],"${TOPDIR}/")==1) p[i]=ENVIRON["INVENTORY_BUILD_DIR"] "/" substr(p[i],11)
                        if(p[i]~/^\// && p[i]!~/\$/) print p[i] "\tbblayers\t" $1 "\t" reference
                    }
                }'"'"' "$2"
            fi
            if [ -r "$3" ]; then
                awk -F "\t" '"'"'$2=="layer_path" && $5=="resolved" {print $4 "\tkas\t" $1 "\t" $3}'"'"' "$3"
            fi
            if [ -n "$1" ]; then
                for path in "$1" "$1/poky/meta" "$1/openembedded-core/meta" "$1"/meta-*; do
                    [ ! -L "$path" ] || continue
                    printf "%s\tproject\t%s\t%s\n" "$path" "$1" "$path"
                done
            fi
        } | while IFS="$tab" read -r path source declaration reference; do
            [ -d "$path" ] || continue
            layer=$(CDPATH= cd -P "$path" && pwd -P) || continue
            [ ! -L "$layer/conf" ] || continue
            [ -f "$layer/conf/layer.conf" ] && [ ! -L "$layer/conf/layer.conf" ] || continue
            printf "%s\t%s\t%s\t%s\n" "$layer" "$source" "$declaration" "$reference"
        done | sort -u
    ' sh "$PROJECT_DIR" "$OUT/build-host/build-settings.tsv" "$OUT/build-host/kas-config.tsv" "$BUILD_DIR"
    capture build-host/layers.tsv --table --partial-output \
        --source 'allowlisted layer.conf fields from canonical layer directories' sh -c '
        printf "layer\tsetting\tvalue\tstate\n"
        [ -r "$1" ] || exit 0
        awk -F "\t" '"'"'NR>1 && !seen[$1]++ {print $1}'"'"' "$1" | while IFS= read -r layer; do
            file=$layer/conf/layer.conf
            awk -v layer="$layer" '"'"'
                BEGIN {OFS="\t"}
                END {if(!seen) print layer,"layer.conf","-","literal"}
                /^[[:space:]]*(BBFILE_COLLECTIONS|LAYERDEPENDS_[A-Za-z0-9_-]+|LAYERSERIES_COMPAT_[A-Za-z0-9_-]+|LAYERSERIES_CORENAMES|LAYERVERSION_[A-Za-z0-9_-]+)[[:space:]]*([?:+.]?=|[?][?]=)/ {
                    if(index($0,"${@") || index($0,sprintf("%c",96))) next
                    key=$0; sub(/^[[:space:]]*/,"",key); sub(/[[:space:]:?+.=].*$/,"",key)
                    value=$0; sub(/^[^=]*=[[:space:]]*/,"",value); sub(/[[:space:]]+#.*/,"",value)
                    sub(/^["\047]/,"",value); sub(/["\047][[:space:]]*$/,"",value)
                    print layer,key,value,(value~/\$/?"expression":"literal"); seen=1
                }'"'"' "$file"
        done
    ' sh "$OUT/build-host/layer-discovery.tsv"
}

collect_project_summary() {
    capture build-host/project-summary.tsv --table \
        --source 'unique checkout, layer and configuration records from the saved project evidence' \
        env "INVENTORY_DATA=$OUT" awk -F '\t' '
        function row(scope,field,value,head,branch,state,sources) {
            if(value=="" || value=="-" || seen[scope,field,value]++) return
            print scope,field,value,(head!=""?head:"-"),(branch!=""?branch:"-"),(state!=""?state:"-"),(sources!=""?sources:"-")
        }
        function read_sources(file,labels,   line,f,found) {
            if((getline line < file)>0) while((getline line < file)>0) {
                split(line,f,FS)
                if(!found[f[1],f[2]]++) labels[f[1]]=labels[f[1]] (labels[f[1]]!=""?",":"") f[2]
            }
            close(file)
        }
        BEGIN {
            OFS=FS; root=ENVIRON["INVENTORY_DATA"]
            print "scope","field","value","head","branch","working_tree","sources"
            read_sources(root "/build-host/repository-discovery.tsv",repositories)
            read_sources(root "/build-host/layer-discovery.tsv",layers)
            file=root "/build-host/project-git.tsv"
            if((getline < file)>0)
                while((getline < file)>0) row("observed","repository",$1,$2,$3,$4,repositories[$1])
            close(file)
            file=root "/build-host/layers.tsv"
            if((getline < file)>0) while((getline < file)>0) {
                row("observed","layer",$1,"","","",layers[$1])
                if($2=="LAYERSERIES_CORENAMES" && $4=="literal") {
                    n=split($3,series,/[[:space:]]+/)
                    for(i=1;i<=n;i++) row("layer_declaration","release",series[i])
                }
            }
            close(file)
            file=root "/build-host/kas-config.tsv"
            if((getline < file)>0) while((getline < file)>0) {
                if($2=="setting") row("kas_declaration",$3,$4)
                if($2=="repo_branch" && $3~/^(poky|openembedded-core|oe-core)$/)
                    row("kas_declaration","core_branch",$4)
            }
            close(file)
            file=root "/build-host/build-settings.tsv"
            if((getline < file)>0) while((getline < file)>0)
                if($2~/^(MACHINE|DISTRO|IMAGE_BASENAME|IMAGE_NAME)$/)
                    row("static_build",tolower($2),$4)
            close(file)
        }' /dev/null
}

collect_build_host() {
    capture build-host/cpu-topology.txt lscpu
    readfile build-host/memory.txt /proc/meminfo
    readfile build-host/swap.txt /proc/swaps
    # $$ still names the unrestricted collector when capture starts a child.
    readfile build-host/process-limits.txt "/proc/$$/limits"
    readfile build-host/file-limits.txt /proc/sys/fs/file-max
    readfile build-host/user-namespaces.txt /proc/sys/user/max_user_namespaces
    readfile build-host/unprivileged-userns.txt /proc/sys/kernel/unprivileged_userns_clone
    for resource in cpu memory io; do
        readfile "build-host/pressure-$resource.txt" "/proc/pressure/$resource"
    done
    capture build-host/platform.tsv --source 'non-serial DMI, NUMA and KVM availability' sh -c '
        for field in sys_vendor product_name product_version board_vendor board_name bios_vendor bios_version; do
            file=/sys/class/dmi/id/$field
            [ -r "$file" ] || continue
            IFS= read -r value < "$file" && printf "%s\t%s\n" "$field" "$value"
        done
        for node in /sys/devices/system/node/node[0-9]*; do
            [ -r "$node/cpulist" ] || continue
            IFS= read -r cpus < "$node/cpulist" && printf "%s\t%s\n" "${node##*/}" "$cpus"
        done
        if [ -c /dev/kvm ]; then
            printf "kvm_device\tpresent\n"
            if [ -r /dev/kvm ] && [ -w /dev/kvm ]; then printf "kvm_access\tread_write\n"; else printf "kvm_access\trestricted\n"; fi
        else
            printf "kvm_device\tnot_exposed\n"
        fi'
    for tool in gcc g++ clang make cmake ninja git python3 python perl gawk kas docker podman bmaptool         tar gzip xz bzip2 zstd zip; do
        if have "$tool"; then
            case "$tool" in zip) option=-v ;; *) option=--version ;; esac
            capture "build-host/$tool-version.txt" --stderr-output --source "PATH executable: $(command -v "$tool") $option" "$tool" "$option"
        else
            record "build-host/$tool-version.txt" missing_command - "$tool"
        fi
    done
    if have bitbake; then
        capture build-host/bitbake-path.txt --source 'command -v bitbake (not executed)' sh -c 'command -v bitbake'
    else
        na build-host/bitbake-path.txt 'BitBake availability depends on the configured build environment'
    fi
    [ "$SANITIZE" -eq 0 ] || return 0
    capture build-host/host-identity.tsv --source 'saved host name and architecture' awk '
        FILENAME==ARGV[1] && FNR==1 {print "hostname\t" $0}
        FILENAME==ARGV[2] && FNR==1 {print "architecture\t" $0}
    ' "$OUT/system/hostname.txt" "$OUT/system/architecture.txt"
    if [ -n "$BUILD_DIR$PROJECT_DIR" ]; then
        if [ -n "$PROJECT_DIR" ]; then collect_kas_project; fi
        collect_layer_information
        if have git; then collect_project_git; else record build-host/project-git.tsv missing_command - git; fi
        collect_project_summary
        capture build-host/project-revisions.tsv --source 'saved checkout HEAD and local BitBake version declarations' sh -c '
            if [ -r "$1" ]; then awk -F "\t" '"'"'NR>1 {print $1 "\t" $2}'"'"' "$1"; fi
            shift
            for dir do
                [ -n "$dir" ] || continue
                for file in "$dir"/bitbake/lib/bb/__init__.py "$dir"/poky/bitbake/lib/bb/__init__.py "$dir"/lib/bb/__init__.py; do
                    [ -f "$file" ] && [ -r "$file" ] && [ ! -L "$file" ] || continue
                    awk -v file="$file" '"'"'/^__version__[[:space:]]*=[[:space:]]*["\047][0-9][0-9.]*["\047]/ {print file "\t" $0; exit}'"'"' "$file"
                done
            done' sh "$OUT/build-host/project-git.tsv" "$BUILD_DIR" "$PROJECT_DIR"
        if [ -n "$BUILD_DIR" ]; then
            capture build-host/build-capacity.txt df -kP "$BUILD_DIR"
            capture build-host/build-inodes.txt df -iP "$BUILD_DIR"
            if [ "$BUILD_USAGE" -eq 1 ]; then
                capture build-host/cache-kib.txt --partial-output --source 'du -sk for literal cache paths or build defaults' sh -c '
                    command -v du >/dev/null || exit 78
                    for setting in DL_DIR SSTATE_DIR; do
                        path=$(awk -F "\t" -v key="$setting" '"'"'
                            $2==key {
                                value=$4
                                if($5=="resolved") value=$6
                            }
                            END {print value}'"'"' "$2")
                        case "$path" in
                            "") case "$setting" in DL_DIR) path=$1/downloads ;; *) path=$1/sstate-cache ;; esac ;;
                            "\${TOPDIR}/"*) path=$1/${path#*/} ;;
                            /*) ;;
                            *) printf "Unresolved %s expression\n" "$setting" >&2; continue ;;
                        esac
                        case "$path" in *"\$"*|/) printf "Unresolved or broad %s path\n" "$setting" >&2; continue ;; esac
                        [ ! -d "$path" ] || du -sk "$path" || exit
                    done' sh "$BUILD_DIR" "$OUT/build-host/build-settings.tsv"
            else
                omit build-host/cache-kib.txt 'directory usage requires --build-usage'
            fi
        fi
    fi
    if [ -S /run/docker.sock ] && have docker; then
        collect_container_host docker -H unix:///run/docker.sock
    fi
    if [ -S /run/podman/podman.sock ] && have podman; then
        collect_container_host podman --remote --url unix:///run/podman/podman.sock
    fi
}

collect_container_host() {
    manager=$1
    capture "build-host/$manager-containers.tsv" "$@" ps -a --format '{{.Names}}\t{{.Image}}\t{{.State}}'
    capture "build-host/$manager-images.tsv" "$@" images --format '{{.Repository}}\t{{.Tag}}\t{{.Size}}'
    capture "build-host/$manager-volumes.tsv" "$@" volume ls --format '{{.Name}}\t{{.Driver}}'
    case "$manager" in docker) field='{{.DockerRootDir}}' ;; podman) field='{{.Store.GraphRoot}}' ;; esac
    capture "build-host/$manager-storage.txt" "$@" info --format "$field"
    if [ "$BUILD_USAGE" -eq 1 ]; then capture "build-host/$manager-usage.txt" "$@" system df; fi
}

collect_build_correlation() {
    capture system/build-correlation.tsv --table --source 'saved host, project, build, artifact and image identifiers' \
        env "INVENTORY_DATA=$OUT" awk -F '\t' '
        function evidence(path) {file=root "/" path}
        function row(scope,key,value,state,source) {
            if(value!="" && value!="-" && value!="unknown" && value!="unavailable") print scope,key,value,state,source
        }
        BEGIN {
            root=ENVIRON["INVENTORY_DATA"]; OFS=FS
            print "scope","field","value","state","evidence"
            evidence("build-host/platform.tsv")
            while((getline < file)>0) if($1=="product_name") row("build_host","platform",$2,"observed","build-host/platform.tsv")
            close(file)
            evidence("build-host/host-identity.tsv")
            while((getline < file)>0) row("build_host",$1,$2,"observed","build-host/host-identity.tsv")
            close(file)
            evidence("build-host/project-git.tsv")
            while((getline < file)>0) if($2~/^[a-f0-9]+$/) row("checkout","revision",$2,"observed",$1)
            close(file)
            evidence("build-host/kas-config.tsv")
            while((getline < file)>0) if($2=="setting") {
                key=$3; if(key=="target") key="image"
                row("project",key,$4,$5,$1)
            }
            close(file)
            evidence("build-host/build-settings.tsv")
            while((getline < file)>0) if($2~/^(MACHINE|DISTRO|IMAGE_BASENAME|IMAGE_NAME|BUILD_ID)$/) {
                key=tolower($2); if(key~/^image_/) key="image"
                row("configured_build",key,$4,$5,$1)
            }
            close(file)
            evidence("yocto/artifacts.tsv")
            while((getline < file)>0) if($0~/\.(manifest|spdx)(\.|$)|sbom/) {
                name=$0; sub(/^.*\//,"",name)
                if(!seen[$0]++) row("artifact","filename",name,"observed",$0)
            }
            close(file)
            evidence("system/build-identification.tsv")
            while((getline < file)>0) {
                if($1=="image_build_identity") row("inspected_system","build_id",$2,$3,$4)
                if($1=="build_system_release") row("inspected_system","yocto_release",$2,$3,$4)
            }
            close(file)
            evidence("yocto/build.tsv")
            while((getline < file)>0) {
                i=index($2,"="); if(!i) continue
                key=substr($2,1,i-1); gsub(/[[:space:]]/,"",key)
                if(key!~/^(MACHINE|DISTRO|IMAGE_BASENAME|IMAGE_NAME|BUILD_ID)$/) continue
                value=substr($2,i+1); gsub(/^[[:space:]"\047]+|[[:space:]"\047]+$/,"",value)
                key=tolower(key); if(key~/^image_/) key="image"
                row("inspected_system",key,value,"published",$1)
            }
            close(file)
        }' /dev/null
}

# Release requirements are kept as data so rule updates need no collector changes.
# Wrynose uses the 6.0 Reference Manual, sections 1.3 and 1.5.
yocto_host_requirements() {
    cat <<'RULES'
tool|kirkstone|git|1.8.3.1
tool|kirkstone|tar|1.28
tool|kirkstone|python3|3.6.0
tool|kirkstone|make|4.0
tool|kirkstone|gcc|7.5
tool|scarthgap|git|1.8.3.1
tool|scarthgap|tar|1.28
tool|scarthgap|python3|3.8.0
tool|scarthgap|make|4.0
tool|scarthgap|gcc|8.0
tool|wrynose|git|1.8.3.1
tool|wrynose|tar|1.28
tool|wrynose|python3|3.9.0
tool|wrynose|make|4.0
tool|wrynose|gcc|10.1
distribution|wrynose|almalinux|8 9
distribution|wrynose|centos|9
distribution|wrynose|debian|11 12 13
distribution|wrynose|fedora|42 43
distribution|wrynose|opensuse-leap|15.6 16.0
distribution|wrynose|rocky|8 9
distribution|wrynose|ubuntu|22.04 24.04 25.04 25.10 26.04
legacy|wrynose|fedora|39 40
legacy|wrynose|opensuse-leap|15.5
legacy|wrynose|ubuntu|25.04
RULES
}

assess_yocto_requirements() {
    yocto_host_requirements | capture "$1" --table \
        --source 'saved host PATH and distribution evidence assessed against Yocto reference manuals' \
        env "INVENTORY_DATA=$OUT" awk -F '[|]' -v kind="$2" \
        -v distro="$(release_value ID)" -v distro_version="$(release_value VERSION_ID)" -v distro_name="$(release_value NAME)" '
        function compare(version,minimum,   a,b,j) {
            split(version,a,"."); split(minimum,b,".")
            for(j=1;j<=4;j++) if(a[j]+0!=b[j]+0) return a[j]+0>b[j]+0
            return 1
        }
        function version_in(file,tool,   line,version) {
            while((getline line < file)>0) {
                if(line !~ patterns[tool]) continue
                sub(patterns[tool],"",line)
                if(tool=="gcc") sub(/^[[:space:]]*\([^)]*\)[[:space:]]*/,"",line)
                if(match(line,/^[0-9]+(\.[0-9]+)+/)) {
                    version=substr(line,RSTART,RLENGTH)
                    break
                }
            }
            close(file)
            return version
        }
        function check(release,tool,minimum,   path,version,state) {
            path="build-host/" tool "-version.txt"
            version=""; state="unknown"
            if(status[path]=="missing_command") state="missing"
            else if(status[path]~/^(ok|warning)$/) {
                version=version_in(root "/" path,tool)
                if(version=="") version=version_in(root "/" path ".stderr",tool)
                if(version!="") state=(compare(version,minimum)?"satisfied":"unsatisfied")
            }
            print release,tool,(version!=""?version:"-"),minimum,state
        }
        BEGIN {
            OFS="\t"; root=ENVIRON["INVENTORY_DATA"]
            if(kind=="tool") print "release","tool","observed_version","minimum","assessment"
            else print "release","distribution","version","assessment"
            file=root "/build-host/layers.tsv"
            while((getline line < file)>0) {
                split(line,f,"\t")
                if(f[2]!="LAYERSERIES_CORENAMES" || f[4]!="literal") continue
                count=split(f[3],series,/[[:space:]]+/)
                for(i=1;i<=count;i++) if(series[i]!="") releases[series[i]]=1
            }
            close(file)
            file=root "/build-host/kas-config.tsv"
            while((getline line < file)>0) {
                split(line,f,"\t")
                if(f[2]=="repo_branch" && f[3]~/^(poky|openembedded-core|oe-core)$/) releases[f[4]]=1
            }
            close(file)
            file=root "/manifest.tsv"
            while((getline line < file)>0) {split(line,f,"\t"); status[f[1]]=f[2]}
            close(file)
            patterns["git"]="^git version "
            patterns["tar"]="^tar [(]GNU tar[)] "
            patterns["python3"]="^Python "
            patterns["make"]="^GNU Make "
            patterns["gcc"]="^gcc "
        }
        $1=="tool" && ($2 in releases) && kind=="tool" {
            has_rule[$2]=1
            check($2,$3,$4)
        }
        $1~/^(distribution|legacy)$/ && ($2 in releases) && kind=="distribution" {
            has_rule[$2]=1
            if($3!=distro || (distro=="centos" && distro_name!~/Stream/)) next
            count=split($4,versions," ")
            for(i=1;i<=count;i++) if(versions[i]==distro_version) {
                if($1=="legacy") legacy[$2]=1
                else supported[$2]=1
            }
        }
        END {
            for(release in releases) {
                if(kind=="tool") {
                    if(!(release in has_rule)) print release,"-","-","-","no_rule"
                    continue
                }
                state="unknown"
                if(distro!="" && distro_version!="" && (distro!="centos" || distro_name!="") && release in has_rule) {
                    if(legacy[release]) state="legacy_tested"
                    else if(supported[release]) state="documented"
                    else state="unlisted"
                }
                print release,(distro!=""?distro:"-"),(distro_version!=""?distro_version:"-"),state
            }
        }'
}

assess_yocto_prerequisites() {
    assess_yocto_requirements build-host/yocto-prerequisites.tsv tool
    assess_yocto_requirements build-host/yocto-host-distribution.tsv distribution
}

printf '%s\n' 'Collecting system, kernel and hardware...'
capture system/kernel-release.txt uname -r
capture system/architecture.txt uname -m
capture system/kernel.txt uname -srm
sensitive system/hostname.txt hostname
OS_RELEASE=/etc/os-release
[ -e "$OS_RELEASE" ] || OS_RELEASE=/usr/lib/os-release
if [ "$SANITIZE" -eq 1 ] && [ -r "$OS_RELEASE" ]; then
    capture system/os-release.txt --source "$OS_RELEASE (release fields)" awk '
        /^(NAME|PRETTY_NAME|ID|ID_LIKE|VERSION|VERSION_ID|VERSION_CODENAME|BUILD_ID|IMAGE_ID|IMAGE_VERSION|VARIANT|VARIANT_ID|CPE_NAME)=/
    ' "$OS_RELEASE"
else
    readfile system/os-release.txt "$OS_RELEASE"
fi
OS_ID=$(release_value ID)
OS_LIKE=$(release_value ID_LIKE)
BASE_DISTRO=unavailable
BASE_VERSION=unavailable
case " $OS_ID $OS_LIKE " in
    *" debian "*) BASE_DISTRO=debian ;;
esac
if [ "$BASE_DISTRO" = unavailable ] && [ -r /etc/debian_version ] && have dpkg-query; then
    BASE_DISTRO=debian
fi
if [ "$BASE_DISTRO" = debian ]; then
    BASE_VERSION=$(awk 'NR==1 {gsub(/[^ -~]/,"?"); print substr($0,1,300)}' /etc/debian_version 2>/dev/null)
    if [ -z "$BASE_VERSION" ] && [ "$OS_ID" = debian ]; then BASE_VERSION=$(release_value VERSION_ID); fi
    BASE_VERSION=${BASE_VERSION:-unavailable}
else
    case " $OS_ID $OS_LIKE " in
        *" fedora "*) BASE_DISTRO=fedora ;;
        *" rhel "*) BASE_DISTRO=rhel ;;
        *" alpine "*) BASE_DISTRO=alpine ;;
        *" arch "*) BASE_DISTRO=arch ;;
        *" suse "*|*" opensuse "*) BASE_DISTRO=suse ;;
    esac
fi
if [ "$BASE_DISTRO" = "$OS_ID" ] && [ "$BASE_VERSION" = unavailable ]; then
    BASE_VERSION=$(release_value VERSION_ID)
    BASE_VERSION=${BASE_VERSION:-unavailable}
fi
PACKAGE_MANAGERS=
if have dpkg-query || { have dpkg && [ -f /var/lib/dpkg/status ]; }; then
    PACKAGE_MANAGERS=dpkg
fi
for manager in opkg rpm apk pacman; do
    if have "$manager"; then PACKAGE_MANAGERS="${PACKAGE_MANAGERS:+$PACKAGE_MANAGERS, }$manager"; fi
done
if [ "$SANITIZE" -eq 1 ]; then
    omit system/build.txt 'vendor build file excluded by --sanitize'
elif [ -r /etc/build ]; then
    capture system/build.txt --source '/etc/build (identity fields only)' awk '
        /^[[:space:]]*(DISTRO|DISTRO_VERSION|MACHINE|IMAGE_BASENAME|IMAGE_VERSION|YOCTO_VERSION|BUILD_ID|BUILDNAME|BUILD_TIMESTAMP|DATETIME|TIMESTAMP|FIRMWARE_VERSION)[[:space:]]*=/ ||
        (NR==1 && /^[A-Za-z0-9._ -]+$/)
    ' /etc/build
else
    missing_path system/build.txt /etc/build
fi
for release in firmware-version image-version lsb-release iris-release torizon-release version; do
    [ -r "/etc/$release" ] || continue
    capture "system/release-$release.txt" --source "/etc/$release (identity fields only)" awk '
        /^[[:space:]]*(DISTRIB_(ID|RELEASE|CODENAME|DESCRIPTION)|VERSION|VERSION_ID|FIRMWARE_VERSION|BUILD_ID|IMAGE_VERSION|IRIS_SUITE)[[:space:]]*=/ ||
        (NR==1 && /^[A-Za-z0-9 ._+\/-]+$/)
    ' "/etc/$release"
done
readfile system/version.txt /etc/version
readfile system/yocto-version.txt /etc/yocto-version
for marker in oe-release openembedded-release poky-release; do
    if [ -f "/etc/$marker" ]; then
        capture "system/$marker.txt" --source "/etc/$marker (known marker and release fields)" awk '
            /^[A-Za-z0-9_. -]+$/ || /^(DISTRO|DISTRO_VERSION|VERSION|VERSION_ID|YOCTO_VERSION|ID)=/
        ' "/etc/$marker"
    fi
done
# Extract provenance indicators from the live version even in reduced mode,
# without retaining builder names, hostnames or the full compiler banner.
capture system/kernel-build-markers.tsv --source '/proc/version (OpenEmbedded indicators)' awk '
    /\(oe-user@oe-host\)/ {print "openembedded_builder"}
    /[A-Za-z0-9]+-[A-Za-z0-9_]+-linux(-gnu)?-gcc/ && !/\(Debian / {print "cross_compiler"}
' /proc/version
if [ -n "$BUILD_DIR$PROJECT_DIR" ]; then collect_build_configuration; fi
if [ "$SANITIZE" -eq 1 ]; then
    omit yocto/artifacts.tsv 'artifact paths excluded by --sanitize'
elif [ "$MODE" = full ] || [ -n "$BUILD_DIR$PROJECT_DIR" ]; then
    artifact_search=
    if [ -n "$BUILD_DIR" ]; then artifact_search=$OUT/yocto/.artifact-search.tsv; fi
    capture yocto/artifacts.tsv --check-diagnostics --partial-output --source 'selected on-target and supplied Yocto artifact locations' sh -c '
        search=$1; shift
        if [ -n "$search" ]; then printf "setting\tpath\tstatus\n" > "$search" || exit 1; fi
        artifact_dir() {
            [ -d "$1" ] && [ ! -L "$1" ] || return 1
            if [ ! -r "$1" ] || [ ! -x "$1" ]; then
                printf "Permission denied: %s\n" "$1" >&2
                denied=yes
                return 1
            fi
        }
        artifacts() {
            for dir do
                artifact_dir "$dir" || continue
                for path in "$dir"/buildhistory "$dir"/metadata-revs "$dir"/*.manifest \
                    "$dir"/*.spdx "$dir"/*.spdx.json* "$dir"/*.spdx.tar* \
                    "$dir"/*sbom*.json "$dir"/*sbom*.xml; do
                    [ ! -L "$path" ] || continue
                    if [ ! -f "$path" ]; then
                        [ -d "$path" ] && [ "${path##*/}" = buildhistory ] || continue
                    fi
                    printf "%s\n" "$path"
                    found=yes
                done
            done
        }
        deploy_artifacts() {
            artifact_dir "$1" || return 0
            if artifact_dir "$1/images"; then artifacts "$1"/images/*; fi
            if artifact_dir "$1/spdx"; then
                artifacts "$1/spdx"
                for arch in "$1"/spdx/*; do
                    artifact_dir "$arch" || continue
                    artifacts "$arch" "$arch"/*
                done
            fi
        }
        search_configured_path() {
            key=$1 dir=$2 state=$3
            found=no denied=no
            case "$state" in
                resolved) ;;
                *) printf "%s\t%s\tunresolved\n" "$key" "$dir" >> "$search"; return ;;
            esac
            if [ -L "$dir" ]; then
                result=symlink_skipped
            elif [ -d "$dir" ]; then
                case "$key" in
                    TMPDIR) if artifact_dir "$dir"; then
                        dir=$dir/deploy
                        if [ -d "$dir" ]; then deploy_artifacts "$dir"; else result=missing_directory; fi
                    fi ;;
                    DEPLOY_DIR) artifacts "$dir"; deploy_artifacts "$dir" ;;
                    DEPLOY_DIR_IMAGE) artifacts "$dir" ;;
                esac
                if [ "$denied" = yes ]; then
                    if [ "$found" = yes ]; then result=partial; else result=insufficient_permissions; fi
                elif [ "$found" = yes ]; then result=found
                else result=${result:-empty}; fi
            elif [ -e "$dir" ]; then
                result=not_directory
            else
                parent=${dir%/*}
                while [ -n "$parent" ] && [ ! -d "$parent" ]; do parent=${parent%/*}; done
                if [ ! -x "${parent:-/}" ]; then
                    printf "Permission denied: %s\n" "$dir" >&2
                    result=insufficient_permissions
                else result=missing_directory; fi
            fi
            printf "%s\t%s\t%s\n" "$key" "$dir" "$result" >> "$search"
        }
        artifacts /etc /usr/share /usr/share/buildinfo /usr/share/spdx /usr/share/sbom /boot
        if [ -d /var/lib/buildhistory ] && [ ! -L /var/lib/buildhistory ]; then
            printf "%s\n" /var/lib/buildhistory
        fi
        settings=$1; shift
        for dir do
            [ -n "$dir" ] || continue
            artifacts "$dir"
            deploy_artifacts "$dir/deploy"
            for tmp in "$dir"/tmp*; do
                artifact_dir "$tmp" || continue
                deploy_artifacts "$tmp/deploy"
            done
        done
        if [ -n "$search" ] && [ -r "$settings" ]; then
            awk -F "\t" '"'"'$2~/^(TMPDIR|DEPLOY_DIR|DEPLOY_DIR_IMAGE)$/ {
                path=($5=="resolved"?$6:$4)
                if(path=="") path="-"
                if(!seen[$2,path,$5]++) print $2 "\t" path "\t" $5
            }'"'"' "$settings" |
                while IFS="$(printf "\t")" read -r key dir state; do
                    (search_configured_path "$key" "$dir" "$state")
                done
        fi' sh "$artifact_search" "$OUT/build-host/build-settings.tsv" "$BUILD_DIR" "$PROJECT_DIR"
    if [ -n "$artifact_search" ] && [ -r "$artifact_search" ]; then
        capture yocto/artifact-search.tsv --table --source 'results for explicitly configured artifact search paths' cat "$artifact_search"
        rm -f "$artifact_search"
    fi
fi
capture_build_identity
YOCTO=unavailable
if [ -r "$OUT/system/build-identification.tsv" ] &&
    awk -F '\t' '$1=="build_system" && $2=="openembedded" {found=1} END {exit !found}' "$OUT/system/build-identification.tsv"; then
    YOCTO=detected
fi
readfile system/debian-version.txt /etc/debian_version
capture system/init.txt cat /proc/1/comm
if have readlink && readlink -v /proc/self/exe >/dev/null 2>&1; then
    capture system/init-executable.txt readlink -v /proc/1/exe
else
    capture system/init-executable.txt readlink /proc/1/exe
fi
capture system/libc.txt --stderr-output --source 'getconf GNU_LIBC_VERSION or ldd --version' sh -c '
    if command -v getconf >/dev/null && version=$(getconf GNU_LIBC_VERSION 2>/dev/null); then
        printf "%s\n" "$version"
        exit 0
    fi
    command -v ldd >/dev/null || exit 78
    version=$(ldd --version 2>&1)
    result=$?
    if [ "$result" -eq 0 ]; then
        printf "%s\n" "$version"
    elif printf "%s\n" "$version" | awk '"'"'/^musl libc/ {musl=1} /^Version [0-9]/ {version=1} END {exit !(musl && version)}'"'"'; then
        printf "%s\n" "$version" | awk '"'"'/^musl libc/ || /^Version [0-9]/ {print}'"'"'
    else
        printf "%s\n" "$version" >&2
        exit "$result"
    fi'
capture system/elf-interpreter.txt --source 'ELF program headers of /bin/sh' sh -c '
    command -v readelf >/dev/null || exit 78
    { readelf -l /bin/sh; printf "INVENTORY_EXIT %s\n" "$?"; } |
        awk '"'"'/Requesting program interpreter/ {print} /^INVENTORY_EXIT / {exit $2}'"'"'
'
capture software/library-files.tsv --source 'existing loader and libc filenames (no executable discovery probes)' sh -c '
    for dir in /lib /usr/lib /lib64 /usr/lib64 /lib/*-linux-* /usr/lib/*-linux-*; do
        for file in "$dir"/ld-linux* "$dir"/ld-musl-* "$dir"/ld-uClibc* "$dir"/libc.so*; do
            [ -e "$file" ] && printf "%s\n" "$file"
        done
    done
    exit 0'
case "$(cat "$OUT/system/init.txt")" in
    systemd) capture system/init-version.txt --stderr-output systemctl --version ;;
    runit|openrc-init|s6-svscan) capture system/init-version.txt --stderr-output "$(cat "$OUT/system/init.txt")" --version ;;
    init|linuxrc)
        if [ -L /sbin/init ] && have readlink; then
            case "$(readlink /sbin/init)" in *busybox*) capture system/init-version.txt --source 'BusyBox init' sh -c 'busybox | awk "NR==1"' ;; esac
        fi ;;
esac
[ -f "$OUT/system/init-version.txt" ] || record system/init-version.txt unsupported - 'no recognized local init version interface'
if have busybox; then
    capture system/busybox.txt --source 'BusyBox version' sh -c 'busybox | awk "NR==1"'
else
    record system/busybox.txt missing_command - busybox
fi
capture system/identity.txt id -u
PRIVILEGED=no
if [ "$(cat "$OUT/system/identity.txt" 2>/dev/null)" = 0 ]; then PRIVILEGED=yes; fi
if [ "$SANITIZE" -eq 1 ]; then
    capture hardware/cpuinfo.txt awk '/^[[:space:]]*[Ss]erial([[:space:]]+[Nn]umber)?[[:space:]]*:/ {next} {print}' /proc/cpuinfo
else
    readfile hardware/cpuinfo.txt /proc/cpuinfo
fi
capture hardware/lscpu.txt lscpu
readfile hardware/meminfo.txt /proc/meminfo
readfile hardware/iomem.txt /proc/iomem
readfile hardware/interrupts.txt /proc/interrupts
readfile hardware/dma.txt /proc/dma
readfile hardware/soc-family.txt /sys/devices/soc0/family
readfile hardware/soc-machine.txt /sys/devices/soc0/machine
readfile hardware/soc-id.txt /sys/devices/soc0/soc_id
readfile hardware/soc-revision.txt /sys/devices/soc0/revision
sensitive_file hardware/soc-serial.txt /sys/devices/soc0/serial_number
sensitive_file kernel/version.txt /proc/version
capture system/kernel-build-date.txt --source '/proc/version (kernel build date only)' awk '
    match($0,/[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]/) {print substr($0,RSTART,RLENGTH); next}
    match($0,/(Mon|Tue|Wed|Thu|Fri|Sat|Sun) [A-Z][a-z][a-z] +[0-9]+ [0-9:]+( [A-Za-z]+)? [0-9][0-9][0-9][0-9]/) {print substr($0,RSTART,RLENGTH)}
' /proc/version
if [ "$SANITIZE" -eq 1 ]; then
    omit kernel/cmdline.txt 'excluded by --sanitize'
elif [ -r /proc/cmdline ]; then
    capture kernel/cmdline.txt --source '/proc/cmdline (credential-like assignments and URI secrets omitted)' awk '
        {
            if (tolower($0) ~ /(^|[[:space:]])[^[:space:]=]*(password|passwd|secret|token|keyfile|api[_-]?key|credential)[^[:space:]=]*=/) {
                print "[command line omitted: credential-like assignment]"
                next
            }
            gsub(/:\/\/[^\/[:space:]@]+@/,"://")
            gsub(/(https?|ftp):[^[:space:]]*[?#][^[:space:]]*/,"[URI omitted]")
            print
        }
    ' /proc/cmdline
else
    missing_path kernel/cmdline.txt /proc/cmdline
fi
readfile kernel/modules.txt /proc/modules
readfile kernel/tainted.txt /proc/sys/kernel/tainted
if [ -s "$OUT/kernel/tainted.txt" ]; then
    capture kernel/taint-flags.tsv --source 'running kernel taint bit mask' awk '
        BEGIN {split("proprietary_module forced_load out_of_spec forced_unload machine_check bad_page userspace_requested kernel_oops acpi_override warning staging_driver firmware_workaround out_of_tree unsigned_module soft_lockup livepatch auxiliary randstruct test",names," ")}
        NR==1 {value=$1; for(bit=0;value>0;bit++) {if(value%2) print bit "\t" ((bit+1) in names?names[bit+1]:"unknown_flag"); value=int(value/2)}}
    ' "$OUT/kernel/tainted.txt"
fi
KREL=$(cat "$OUT/system/kernel-release.txt")
readfile kernel/available-modules.txt "/lib/modules/$KREL/modules.dep"
if [ -r /proc/config.gz ]; then
    if have zcat; then capture kernel/config.txt zcat /proc/config.gz
    elif have gzip; then capture kernel/config.txt gzip -dc /proc/config.gz
    else
        readfile kernel/config.gz /proc/config.gz
        record kernel/config.txt unsupported - 'compressed kernel config requires zcat or gzip'
    fi
elif [ -r "/boot/config-$KREL" ]; then
    readfile kernel/config.txt "/boot/config-$KREL"
else
    if [ -e /proc/config.gz ]; then missing_path kernel/config.txt /proc/config.gz
    else missing_path kernel/config.txt "/boot/config-$KREL"; fi
fi

DT=/sys/firmware/devicetree/base
[ -d "$DT" ] || DT=/proc/device-tree
dtstring devicetree/model.txt "$DT/model"
dtstring devicetree/compatible.txt "$DT/compatible"
if [ -d "$DT/chosen" ]; then
    dtstring boot/uboot-version.txt "$DT/chosen/u-boot,version"
    dtstring boot/barebox-version.txt "$DT/chosen/barebox-version"
fi
if [ "$SANITIZE" -eq 1 ] || { [ "$MODE" != full ] && [ "$DEVICE_TREE" -eq 0 ]; }; then
    omit devicetree/live.dts 'requires non-sanitised full mode or --device-tree'
    omit devicetree/boot.dtb 'requires non-sanitised full mode or --device-tree'
elif [ -d "$DT" ]; then
    capture devicetree/live.dts --dts dtc -I fs -O dts "$DT"
    if awk -F '\t' '$1=="devicetree/live.dts" && $2!~/^(ok|warning|omitted)$/ {fallback=1}
        END {exit !fallback}' "$MANIFEST"; then
        capture devicetree/live-properties.tar --partial-output --source "$DT (raw properties; bounded archive)" \
            tar -cf - -C "$DT" .
    fi
    readfile devicetree/boot.dtb /sys/firmware/fdt
else
    na devicetree/live.dts 'no live device tree exposed'
    readfile devicetree/boot.dtb /sys/firmware/fdt
fi

printf '%s\n' 'Collecting storage, boot and networking...'
# Use kernel geometry and existing udev properties. Linux sysfs counts start
# and size in 512-byte units even when the device has larger logical sectors.
capture storage/layout.tsv --source '/sys/class/block, /run/udev/data and /proc/self/mountinfo' sh -c '
    value() { v=-; if [ -r "$1" ]; then IFS= read -r v < "$1" || :; fi; printf "%s" "$v"; }
    printf "device\tparent\ttype\tmajor_minor\tstart_bytes\tlength_bytes\tend_exclusive_bytes\tlogical_sector\tphysical_sector\tread_only\ttable\tfilesystem\tfilesystem_uuid\tpartition_uuid\tfilesystem_label\tpartition_label\tmounts\n"
    for disk in /sys/class/block/*; do
        [ -d "$disk" ] || continue
        name=${disk##*/}
        case "$name" in loop*|ram*) [ "$(value "$disk/size")" != 0 ] || continue ;; esac
        parent=- type=disk queue=$disk/queue
        case "$name" in dm-*) type=dm ;; mmcblk*boot*) type=emmc_boot; parent=${name%boot*} ;; esac
        if [ -f "$disk/partition" ]; then
            type=partition
            if target=$(readlink "$disk"); then
                target=${target%/*}
                parent=${target##*/}
                queue=/sys/class/block/$parent/queue
            fi
        fi
        id=$(value "$disk/dev")
        printf "%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n" "$name" "$parent" "$type" "$id" \
            "$(value "$disk/start")" "$(value "$disk/size")" "$(value "$queue/logical_block_size")" \
            "$(value "$queue/physical_block_size")" "$(value "$disk/ro")" "$1"
    done | awk -F "\t" '"'"'
        BEGIN {OFS=FS; while ((getline line < "/proc/self/mountinfo")>0) {
            n=split(line,m," "); mounts[m[3]]=mounts[m[3]] (mounts[m[3]]?",":"") m[5]
            for(i=7;i<=n && m[i]!="-";i++); if(i<n) mountfs[m[3]]=m[i+1]
        }}
        {
            table=fs=uuid=puuid=label=plabel="-"
            while ((getline line < (db="/run/udev/data/b" $4))>0) {
                i=index(line,"="); if(!i) continue; key=substr(line,1,i-1); v=substr(line,i+1)
                gsub(/[[:cntrl:]]/,"?",v)
                if (key=="E:ID_PART_TABLE_TYPE") table=v
                if (key=="E:ID_FS_TYPE") fs=v
                if ($10==1) continue
                if (key=="E:ID_FS_UUID") uuid=v
                if (key=="E:ID_PART_ENTRY_UUID") puuid=v
                if (key=="E:ID_FS_LABEL") label=v
                if (key=="E:ID_PART_ENTRY_NAME") plabel=v
            }
            close(db)
            if(fs=="-" && ($4 in mountfs)) fs=mountfs[$4]
            start=$5=="-"?"-":sprintf("%.0f",$5*512)
            length_bytes=$6=="-"?"-":sprintf("%.0f",$6*512)
            end=$5=="-" || $6=="-"?"-":sprintf("%.0f",($5+$6)*512)
            mountpoints=$10==1 || !($4 in mounts)?"-":mounts[$4]
            OFS=FS
            print $1,$2,$3,$4,start,length_bytes,end,$7,$8,$9,table,fs,uuid,puuid,label,plabel,mountpoints
        }'"'"'
' sh "$SANITIZE"
# Keep the old path for consumers of the raw inventory.
capture storage/block-devices.txt --source 'storage/layout.tsv (passive block inventory)' cat "$OUT/storage/layout.tsv"
if [ -d /run/udev/data ]; then
    capture storage/metadata-coverage.tsv --source 'storage/layout.tsv' awk -F '\t' '
        NR>1 {devices++; if ($11!="-" || $12!="-" || $13!="-" || $14!="-") cached++}
        END {print "block_devices\t" devices+0; print "with_cached_identification\t" cached+0}
    ' "$OUT/storage/layout.tsv"
else
    missing_path storage/metadata-coverage.tsv /run/udev/data
fi
if [ "$SANITIZE" -eq 1 ]; then
    omit storage/uuid-duplicates.tsv 'excluded by --sanitize'
    omit storage/mounts.txt 'mount paths and options may contain identifiers'
else
    capture storage/uuid-duplicates.tsv --table --source 'storage/layout.tsv (cached UUIDs only)' awk -F '\t' '
        BEGIN {OFS=FS; print "kind","uuid","devices"}
        NR>1 {for(i=13;i<=14;i++) if($i!="-") {
            k=i SUBSEP tolower($i); dev=k SUBSEP $4
            if(!seen[dev]++) {n[k]++; names[k]=names[k] (names[k]?",":"") $1}
        }}
        END {for(k in n) if(n[k]>1) {split(k,a,SUBSEP); print a[1]==13?"filesystem":"partition",a[2],names[k]}}
    ' "$OUT/storage/layout.tsv"
    readfile storage/mounts.txt /proc/self/mountinfo
    capture_mount_layout
    if have df && have sed; then
        capture_filesystem_usage
    else
        record storage/filesystem-usage.txt missing_command - 'df or sed'
    fi
fi
omit storage/blkid.txt 'direct block content reads disabled'
readfile storage/partitions.txt /proc/partitions
readfile storage/mtd.txt /proc/mtd
readfile storage/filesystems.txt /proc/filesystems
capture storage/overlay-support.txt awk '/overlay/ {print}' /proc/filesystems
capture storage/block-relationships.tsv --source '/sys/class/block/*/{holders,slaves}' sh -c '
    for node in /sys/class/block/*; do
        for direction in holders slaves; do
            for other in "$node/$direction/"*; do
                [ -e "$other" ] && printf "%s\t%s\t%s\n" "${node##*/}" "$direction" "${other##*/}"
            done
        done
    done
    exit 0'
capture storage/device-mapper.tsv --source 'sysfs device-mapper names and UUIDs (no table or keys)' sh -c '
    for node in /sys/class/block/dm-*; do
        [ -d "$node/dm" ] || continue
        for name in name uuid suspended; do
            if [ "$1" -eq 1 ] && [ "$name" != suspended ]; then continue; fi
            if [ -r "$node/dm/$name" ]; then
                IFS= read -r val < "$node/dm/$name"
                printf "%s\t%s\t%s\n" "${node##*/}" "$name" "$val"
            fi
        done
    done' sh "$SANITIZE"
# ubinfo and mtdinfo are replaced with already exposed sysfs attributes.
capture storage/flash.tsv --source '/sys/class/{mtd,ubi} attributes' sh -c '
    for node in /sys/class/mtd/mtd[0-9]* /sys/class/ubi/ubi[0-9]*; do
        [ -d "$node" ] || continue
        for item in name type size erasesize writesize oobsize data_bytes usable_eb_size reserved_ebs \
            total_eraseblocks avail_eraseblocks bad_peb_count max_ec ro_mode mtd_num; do
            [ -r "$node/$item" ] || continue
            IFS= read -r value < "$node/$item" || continue
            printf "%s\t%s\t%s\n" "${node##*/}" "$item" "$value"
        done
    done'
if [ -d /sys/firmware/efi ]; then
    printf 'EFI\n' > "$OUT/system/boot-type.txt"
else
    printf 'EFI not exposed to Linux\n' > "$OUT/system/boot-type.txt"
fi
record system/boot-type.txt ok 0 '/sys/firmware/efi' 0
if [ -d /sys/firmware/efi ]; then
    sensitive boot/efi.txt efibootmgr -v
else
    na boot/efi.txt 'EFI interface not exposed'
fi
if [ -d /sys/firmware/efi ]; then
    sensitive boot/bootctl.txt bootctl --no-pager status
else
    na boot/bootctl.txt 'EFI interface not exposed'
fi
if [ "$BOOT_ENV" -eq 1 ]; then
    if have fw_printenv; then
        capture boot/uboot-env.txt --source 'fw_printenv (selected boot variables only)' sh -c '
            { fw_printenv; printf "INVENTORY_EXIT=%s\n" "$?"; } |
            awk -F = '"'"'$1=="INVENTORY_EXIT" {exit $2}
                $1~/^(bootcount|bootlimit|upgrade_available|BOOT_ORDER|BOOT_[A-Za-z0-9]+_LEFT|boot_slot|rauc_slot|mender_boot_part)$/ &&
                $2~/^[A-Za-z0-9 _,.-]+$/ {print}'"'"''
    else
        record boot/uboot-env.txt missing_command - fw_printenv
    fi
else
    omit boot/uboot-env.txt 'requires explicit --boot-env'
fi
if [ "$SANITIZE" -eq 1 ]; then
    omit network/interfaces.txt 'excluded by --sanitize'
    omit network/routes.txt 'excluded by --sanitize'
    omit network/dns.txt 'excluded by --sanitize'
else
    if have ip; then
        capture network/interfaces.txt ip addr show
        capture network/link.txt ip -details link show
        capture network/routes.txt ip route show table all
        capture network/routes-v6.txt ip -6 route show table all
        capture network/rules.txt ip rule show
    else
        capture network/interfaces.txt ifconfig -a
        capture network/routes.txt route -n
    fi
    readfile network/dns.txt /etc/resolv.conf
    readfile network/kernel-ipv4-routes.txt /proc/net/route
    readfile network/kernel-ipv6-routes.txt /proc/net/ipv6_route
    readfile network/kernel-interfaces.txt /proc/net/dev
fi

if [ "$MODE" = full ]; then
    printf '%s\n' 'Collecting peripherals, software, services and security...'
    # PCI and USB listings below come from existing kernel enumeration.
    omit hardware/pci.txt 'use PCI bus and device metadata from sysfs'
    omit hardware/usb.txt 'use USB bus and device metadata from sysfs'
    sensitive_file hardware/input.txt /proc/bus/input/devices
    readfile hardware/audio.txt /proc/asound/cards
    # Enumerate existing sysfs entries only. Never scan I2C or SPI buses.
    for bus in i2c spi platform mmc pci usb; do
        if [ -d "/sys/bus/$bus/devices" ]; then
            capture "hardware/bus-$bus.txt" ls -l "/sys/bus/$bus/devices"
            capture "hardware/drivers-$bus.txt" ls -l "/sys/bus/$bus/drivers"
            capture "hardware/bindings-$bus.txt" --source "/sys/bus/$bus/devices/*/driver" sh -c 'for d in "$1"/*; do [ -e "$d" ] || continue; if [ -L "$d/driver" ]; then driver=$(readlink "$d/driver") || driver=unknown; printf "%s\t%s\n" "${d##*/}" "${driver##*/}"; else printf "%s\t%s\n" "${d##*/}" unbound; fi; done' sh "/sys/bus/$bus/devices"
        else
            record "hardware/bus-$bus.txt" missing_file - "/sys/bus/$bus/devices"
        fi
    done
    for class in drm rtc watchdog remoteproc thermal hwmon gpio power_supply; do
        [ -d "/sys/class/$class" ] || continue
        capture "hardware/class-$class.txt" ls -l "/sys/class/$class"
    done
    if [ -d /sys/bus/iio/devices ]; then
        capture hardware/iio.txt ls -l /sys/bus/iio/devices
    fi
    sensitive hardware/gpio.txt --check-diagnostics --partial-output gpioinfo
    readfile hardware/clocks.txt /sys/kernel/debug/clk/clk_summary
    readfile hardware/regulators.txt /sys/kernel/debug/regulator/regulator_summary
    sensitive_file hardware/debug-gpio.txt /sys/kernel/debug/gpio
    if [ "$SANITIZE" -eq 0 ] && [ -d /sys/kernel/debug/pinctrl ]; then
        capture hardware/pinctrl.txt sh -c 'for d in /sys/kernel/debug/pinctrl/*; do [ -d "$d" ] || continue; for f in pins pinmux-pins pinconf-pins; do [ -r "$d/$f" ] || continue; printf "\n=== %s ===\n" "$d/$f"; cat "$d/$f"; done; done'
    else
        if [ "$SANITIZE" -eq 1 ]; then omit hardware/pinctrl.txt 'excluded by --sanitize'
        else missing_path hardware/pinctrl.txt /sys/kernel/debug/pinctrl; fi
    fi
    # Enumerate eMMC boot partitions without reading their content.
    for node in /sys/class/block/mmcblk*boot*; do
        [ -d "$node" ] || continue
        name=${node##*/}
        readfile "storage/$name-size-sectors.txt" "$node/size"
        readfile "storage/$name-force-ro.txt" "$node/force_ro"
    done
    if have opkg; then
        capture software/opkg.txt --check-diagnostics --partial-output opkg list-installed
        capture software/opkg-architectures.txt opkg print-architecture
    fi
    if have dpkg-query; then
        capture software/dpkg.txt --check-diagnostics --partial-output dpkg-query -W '-f=${Package}\t${Version}\t${Architecture}\t${db:Status-Abbrev}\n'
    fi
    if have rpm; then capture software/rpm.txt --check-diagnostics --partial-output rpm -qa --qf '%{NAME}\t%{VERSION}-%{RELEASE}\t%{ARCH}\n'; fi
    if have apk; then capture software/apk.txt --check-diagnostics --partial-output apk info -v; fi
    if have pacman; then capture software/pacman.txt --check-diagnostics --partial-output pacman -Q; fi
    if [ -z "$PACKAGE_MANAGERS" ]; then
        na software/packages.txt 'no package manager installed'
        capture software/executable-files.txt --source 'inferred software inventory from standard executable directories' sh -c '
            for dir in /usr/bin /usr/sbin /usr/local/bin /usr/local/sbin /bin /sbin; do
                [ -d "$dir" ] || continue
                if [ -L "$dir" ]; then continue; fi
                for file in "$dir"/*; do
                    [ -f "$file" ] && [ -x "$file" ] && printf "%s\n" "$file"
                done
            done
            exit 0'
    fi
    if [ "$BASE_DISTRO" = debian ]; then collect_debian; else na software/debian.txt 'Debian base not detected'; fi
    capture software/shared-libraries.txt ldconfig -p
    if [ -d /lib/firmware ]; then capture software/firmware.txt find /lib/firmware -print; fi
    if [ -d /usr/share/doc ]; then capture software/doc-directories.txt ls /usr/share/doc; fi

    readfile security/lsm.txt /sys/kernel/security/lsm
    readfile security/lockdown.txt /sys/kernel/security/lockdown
    readfile security/aslr.txt /proc/sys/kernel/randomize_va_space
    readfile security/dmesg-restrict.txt /proc/sys/kernel/dmesg_restrict
    readfile security/kptr-restrict.txt /proc/sys/kernel/kptr_restrict
    capture security/selinux.txt getenforce
    sensitive security/listening-sockets.txt ss -lntu
    if [ "$SANITIZE" -eq 0 ] && [ ! -s "$OUT/security/listening-sockets.txt" ]; then
        capture security/kernel-listening.tsv --source '/proc/net/{tcp,tcp6,udp,udp6}, hex endpoints' sh -c '
            for protocol in tcp tcp6 udp udp6; do
                path=/proc/net/$protocol
                [ -r "$path" ] || continue
                awk -v protocol="$protocol" '"'"'NR>1 && ((protocol~/^tcp/ && $4=="0A") ||
                    (protocol~/^udp/ && $3~/^0+:0000$/)) {print protocol "\t" $2}'"'"' "$path"
            done'
    fi
    sensitive security/nftables.txt nft list ruleset
    sensitive security/iptables.txt iptables-save
    sensitive security/ip6tables.txt ip6tables-save
    readfile boot/efi-platform-size.txt /sys/firmware/efi/fw_platform_size
    # EFI platform size is not a secure boot status. No key material is collected directly.
fi

capture boot/files.tsv --partial-output --source 'selected /boot filenames, /boot/efi and module release directories' sh -c '
    for dir in /boot /boot/efi/EFI /efi/EFI /lib/modules; do
        [ -d "$dir" ] || continue
        if [ ! -r "$dir" ] || [ ! -x "$dir" ]; then printf "Permission denied: %s\n" "$dir" >&2; continue; fi
        if [ "$dir" = /lib/modules ]; then
            for file in "$dir"/*; do [ -d "$file" ] && printf "module_tree\t%s\n" "$file"; done
            continue
        fi
        find "$dir" -xdev \( -type f -o -type l \) -print |
            awk '"'"'
                /\.(dtb|dtbo)$/ {type="device_tree"}
                /\/(vmlinuz|zImage|uImage|Image)([.-]|$)/ {type="kernel_image"}
                /\/(initrd|initramfs)([.-]|$)/ {type="initramfs"}
                /\/(grub\.cfg|extlinux\.conf|boot\.scr|uEnv\.txt|loader\.conf|fw_env\.config)$/ {type="boot_configuration"}
                /\/(grub|uboot|u-boot|barebox|recovery|rescue)[^\/]*$/ {if(type=="") type="boot_or_recovery_artifact"}
                /\.[Ee][Ff][Ii]$/ {type="efi_binary"}
                {if(type!="") print type "\t" $0; type=""}
            '"'"'
    done'
capture boot/integration.tsv --source 'bootloader, kernel hook, initramfs and recovery file presence' sh -c '
    for path in /etc/fw_env.config /etc/fw_env.config.d /etc/barebox-state* /dev/barebox* \
        /sys/firmware/efi /boot/grub /boot/extlinux /boot/loader/entries /boot/efi/EFI /boot/recovery \
        /etc/default/grub /etc/grub.d/* /etc/initramfs-tools/initramfs.conf /etc/initramfs-tools/conf.d/* \
        /etc/initramfs-tools/hooks/* /etc/dracut.conf.d/* /etc/kernel/*/* /usr/lib/kernel/install.d/* \
        /etc/recovery /etc/rauc /etc/swupdate* /etc/mender /ostree/repo /usr/lib/systemd/system/emergency.service \
        /usr/lib/systemd/system/rescue.service; do
        [ -e "$path" ] && printf "%s\n" "$path"
    done
    exit 0'
if [ "$SANITIZE" -eq 0 ]; then
    cmdline=/proc/cmdline
    [ -r "$cmdline" ] || cmdline=/dev/null
    capture boot/root-selection.tsv --source '/proc/cmdline and /proc/self/mountinfo (selected root settings)' awk '
        FILENAME==ARGV[1] {
            for(i=1;i<=NF;i++) if($i~/^(root|rootfstype|rootwait|rootdelay|ro|rw|rauc[.]slot|boot[.]slot|ostree)(=|$)/) {
                gsub(/:\/\/[^\/[:space:]@]+@/,"://",$i)
                sub(/[?#].*/,"",$i)
                print "cmdline\t" $i
            } else if($i~/^[A-Za-z0-9_.-]+[.](ab|slot)=[A-Za-z0-9_.-]+$/) print "vendor_indicator\t" $i
            next
        }
        $5=="/" {for(i=7;i<=NF && $i!="-";i++); print "mounted_root\t" $3 "\t" $4 "\t" $(i+1) "\t" $(i+2)}
    ' "$cmdline" "$OUT/storage/mounts.txt"
    capture boot/redundancy.tsv --source 'storage/layout.tsv (paired 0/1 or A/B labels are layout hints)' awk -F '\t' '
        NR>1 && tolower($16)~/[-_.][ab01]$/ {
            group=tolower(substr($16,1,length($16)-2)); suffix=tolower(substr($16,length($16)))
            if(suffix=="a" || suffix=="0") a[group]=$1 "\t" $16
            else b[group]=$1 "\t" $16
        }
        END {for(g in a) if(g in b) print g "\t" a[g] "\t" b[g]}
    ' "$OUT/storage/layout.tsv"
    if [ "$BOOT_ENV" -eq 1 ] && [ -r "$OUT/boot/uboot-env.txt" ]; then
        capture boot/attempts.tsv --source 'opt-in U-Boot environment (allowlisted counters)' awk -F = '
            $1~/^(bootcount|bootlimit|upgrade_available|BOOT_ORDER|BOOT_[A-Za-z0-9]+_LEFT)$/ &&
                $2~/^[A-Za-z0-9 _,.-]+$/ {print $1 "\t" $2}' "$OUT/boot/uboot-env.txt"
    else
        omit boot/attempts.tsv 'persistent U-Boot counters require --boot-env'
    fi
else
    omit boot/root-selection.tsv 'excluded by --sanitize'
    omit boot/redundancy.tsv 'partition labels excluded by --sanitize'
fi
# Existing boot entries can expose root references. Keep only known directives
# from text config and exclude entire boot scripts, arbitrary arguments and keys.
if [ "$CONFIG" -eq 1 ]; then
    if [ -r /etc/fw_env.config ]; then
        capture boot/uboot-environment-layout.tsv --source '/etc/fw_env.config (device, offsets, sector geometry)' awk '
            /^[[:space:]]*#/ {next}
            $1~/^\/dev\// && $2~/^(0x[0-9a-fA-F]+|[0-9]+)$/ {print $1 "\t" $2 "\t" $3 "\t" $4 "\t" $5}
        ' /etc/fw_env.config
    fi
    if [ -f /boot/boot.scr ]; then
        capture boot/uboot-script-header.txt mkimage -l /boot/boot.scr
    fi
    capture boot/configuration.tsv --source 'selected boot directives and initramfs options' sh -c '
        for file in /boot/extlinux/extlinux.conf /boot/grub/grub.cfg /boot/loader/loader.conf \
            /boot/loader/entries/*.conf /boot/uEnv.txt /etc/initramfs-tools/initramfs.conf /etc/initramfs-tools/conf.d/*; do
            [ -f "$file" ] && [ -r "$file" ] || continue
            awk -v file="$file" '"'"'
                tolower($1)~/^(default|label|linux|linuxefi|kernel|initrd|initrdefi|devicetree|fdt|fdtoverlays)$/ {
                    print file "\t" $1 "\t" $2
                }
                /^(MODULES|COMPRESS|BUSYBOX|FSTYPE|KEYMAP)=[A-Za-z0-9_+-]+$/ {print file "\t" $0}
            '"'"' "$file"
        done'
else
    omit boot/configuration.tsv 'requires --config'
fi
if [ -d "$DT" ]; then
    capture devicetree/nodes.tsv --source 'live device tree node paths and status' sh -c '
        find -L "$1" -type d -print | while IFS= read -r node; do
            state=okay_default
            if [ -r "$node/status" ]; then state=$(tr -d "\000" < "$node/status"); fi
            printf "%s\t%s\n" "${node#"$1"}" "$state"
        done' sh "$DT"
    capture_effective_dt
    for alias in aliases __symbols__; do
        if [ -d "$DT/$alias" ]; then
            capture "devicetree/$alias.tsv" --source "$DT/$alias (string properties)" sh -c '
                for file in "$1"/*; do
                    [ -f "$file" ] && [ -r "$file" ] || continue
                    case "${file##*/}" in name|phandle|linux,phandle) continue ;; esac
                    printf "%s\t" "${file##*/}"; tr "\000" "\n" < "$file"
                done' sh "$DT/$alias"
        else
            missing_path "devicetree/$alias.tsv" "$DT/$alias"
        fi
    done
    capture devicetree/overlays.tsv --source 'kernel configfs device tree overlays (name and status)' sh -c '
        [ -d /sys/kernel/config/device-tree/overlays ] || exit 78
        for overlay in /sys/kernel/config/device-tree/overlays/*; do
            [ -d "$overlay" ] || continue
            printf "%s\t" "${overlay##*/}"
            if [ -r "$overlay/status" ]; then cat "$overlay/status"; else printf "unavailable\n"; fi
        done'
else
    na devicetree/nodes.tsv 'no live device tree exposed'
fi
if [ "$MODE" = full ]; then
    capture hardware/device-bindings.tsv --source 'enumerated sysfs devices, driver/module links, modalias and OF node' sh -c '
        printf "bus\tdevice\tdriver\tmodule\tmodalias\tdevice_tree_node\n"
        for bus in i2c spi platform mmc pci usb mdio rpmsg sound; do
            for dev in "/sys/bus/$bus/devices/"*; do
                [ -e "$dev" ] || continue
                driver=unbound module=- modalias=- of_node=-
                if [ -L "$dev/driver" ]; then
                    driver=$(readlink "$dev/driver")
                    driver=${driver##*/}
                fi
                if [ -L "$dev/driver/module" ]; then
                    module=$(readlink "$dev/driver/module")
                    module=${module##*/}
                fi
                if [ -r "$dev/modalias" ]; then IFS= read -r modalias < "$dev/modalias" || :; fi
                if [ -L "$dev/of_node" ]; then
                    target=$(readlink -f "$dev/of_node") && of_node=${target#/sys/firmware/devicetree/base}
                fi
                printf "%s\t%s\t%s\t%s\t%s\t%s\n" "$bus" "${dev##*/}" "$driver" "$module" "$modalias" "$of_node"
            done
        done'
    capture hardware/device-firmware.tsv --source 'modinfo firmware declarations for bound kernel modules' sh -c '
        command -v modinfo >/dev/null || exit 78
        awk -F "\t" '"'"'NR>1 && $4!="-" && !seen[$4]++ {print $4}'"'"' "$1" | while IFS= read -r module; do
            modinfo -F firmware "$module" | awk -v module="$module" '"'"'NF {print module "\t" $0}'"'"'
        done' sh "$OUT/hardware/device-bindings.tsv"
    if [ -r "/lib/modules/$KREL/modules.builtin.modinfo" ]; then
        capture kernel/builtin-firmware.tsv --source "/lib/modules/$KREL/modules.builtin.modinfo (firmware declarations)" sh -c '
            tr "\000" "\n" < "$1" | awk -F "[.]firmware=" '"'"'NF==2 {print $1 "\t" $2}'"'"'
        ' sh "/lib/modules/$KREL/modules.builtin.modinfo"
    else
        missing_path kernel/builtin-firmware.tsv "/lib/modules/$KREL/modules.builtin.modinfo"
    fi
    capture hardware/peripherals.tsv --check-diagnostics --partial-output \
        --source 'allowlisted sysfs class and bus attributes' sh -c "$SYSFS_ATTRIBUTES"'
        attributes() {
            node=$1; shift
            [ -d "$node" ] || return 0
            for item do
                attribute "$node/$item" "$node" "$item"
            done
        }
        for node in /sys/class/drm/card*-*; do attributes "$node" status enabled modes; done
        for node in /sys/bus/mdio_bus/devices/*; do attributes "$node" phy_id phy_interface attached_dev; done
        for node in /sys/class/net/*; do
            attributes "$node" type operstate carrier mtu
            attributes "$node/phydev" phy_id phy_interface
        done
        for node in /sys/bus/usb/devices/*; do attributes "$node" idVendor idProduct bDeviceClass busnum devpath speed; done
        for node in /sys/class/usb_role/* /sys/class/typec/port*; do attributes "$node" role data_role power_role; done
        for node in /sys/bus/sound/devices/* /sys/bus/hdaudio/devices/* /sys/bus/ac97/devices/*; do attributes "$node" vendor_id chip_name modalias; done
        for node in /sys/class/gpio/gpiochip* /sys/bus/gpio/devices/gpiochip*; do attributes "$node" label base ngpio; done
        for node in /sys/class/regulator/*; do attributes "$node" name state microvolts num_users; done
        for node in /sys/class/pwm/pwmchip*; do
            attributes "$node" npwm
            for channel in "$node"/pwm[0-9]*; do attributes "$channel" enable period duty_cycle polarity; done
        done
        for node in /sys/class/rtc/*; do attributes "$node" name hctosys; done
        for node in /sys/class/watchdog/*; do attributes "$node" identity state timeout bootstatus status; done
        for node in /sys/class/thermal/thermal_zone*; do attributes "$node" type policy mode; done
        for node in /sys/class/hwmon/*; do attributes "$node" name; done
        for node in /sys/devices/system/cpu/cpufreq/policy*; do
            attributes "$node" scaling_driver scaling_governor scaling_available_governors cpuinfo_min_freq cpuinfo_max_freq related_cpus
        done
        for node in /sys/class/remoteproc/*; do attributes "$node" name state firmware; done
        for node in /sys/bus/rpmsg/devices/*; do attributes "$node" name src dst; done
        for node in /sys/class/tpm/tpm[0-9]*; do attributes "$node" tpm_version_major; done
        exit "${failed:-0}"'
    capture storage/emmc.tsv --check-diagnostics --partial-output \
        --source 'eMMC kernel sysfs attributes (no MMC commands)' sh -c "$SYSFS_ATTRIBUTES"'
        for card in /sys/bus/mmc/devices/*; do
            [ -r "$card/type" ] || continue
            IFS= read -r type < "$card/type"
            [ "$type" = MMC ] || continue
            fields="name csd ext_csd life_time pre_eol_info rev fwrev manfid oemid date"
            if [ "$1" -eq 0 ]; then fields="$fields cid"; fi
            for field in $fields; do
                attribute "$card/$field" "${card##*/}" "$field"
            done
        done
        exit "${failed:-0}"' sh "$SANITIZE"
    if [ "$SANITIZE" -eq 0 ] && have ip; then
        capture hardware/can.txt ip -details link show type can
    else
        omit hardware/can.txt 'see sysfs network type evidence; detailed CAN requires ip and ordinary collection'
    fi
    if [ "$RUNTIME" -eq 1 ]; then
        capture performance/hwmon.tsv --source 'exposed hwmon readings' sh -c '
            for path in /sys/class/hwmon/*/*_input; do
                [ -r "$path" ] || continue
                IFS= read -r val < "$path" || continue
                printf "%s\t%s\n" "$path" "$val"
            done'
    fi
fi

for module_index in modules.builtin modules.builtin.modinfo modules.alias modules.softdep; do
    case "$module_index" in
        modules.builtin) readfile kernel/builtin-modules.txt "/lib/modules/$KREL/$module_index" ;;
        modules.builtin.modinfo) : ;; # NUL-delimited firmware records are handled below.
        *) readfile "kernel/$module_index.txt" "/lib/modules/$KREL/$module_index" ;;
    esac
done
for link in build source; do
    file=/lib/modules/$KREL/$link
    if [ -L "$file" ]; then
        capture "kernel/module-$link-link.txt" readlink "$file"
    else
        missing_path "kernel/module-$link-link.txt" "$file"
    fi
done
if [ -r "$OUT/kernel/config.txt" ]; then
    capture kernel/capabilities.txt --source 'selected build settings from kernel/config.txt' awk '
        /^(# )?CONFIG_(PREEMPT|HZ[=_]|HIGH_RES_TIMERS|MMU|SWAP|ZRAM|CGROUP|NAMESPACES|BPF|SECCOMP|SECURITY|LSM|DM_|BLK_DEV_DM|PSTORE|FS_|EXT4|BTRFS|OVERLAY_FS|SQUASHFS|EROFS|UBIFS|MTD|NET|IPV6|CAN|USB|DRM|SND|MMC|SPI|I2C|GPIO|PINCTRL|REGULATOR|COMMON_CLK|PWM|RTC|WATCHDOG|THERMAL|HWMON|REMOTEPROC|RPMSG|TCG_TPM)/' \
        "$OUT/kernel/config.txt"
fi
capture kernel/running-facilities.tsv --source 'runtime procfs/sysfs evidence (presence is not policy enforcement)' sh -c '
    for path in /proc/swaps /sys/fs/pstore /sys/fs/cgroup/cgroup.controllers /sys/fs/selinux/enforce \
        /sys/kernel/security/apparmor/profiles /sys/module/dm_verity /sys/module/overlay \
        /sys/module/lockdown /sys/devices/system/cpu/realtime /proc/sys/kernel/seccomp/actions_avail; do
        [ -e "$path" ] || continue
        printf "%s\n" "$path"
    done
    exit 0'
readfile kernel/realtime.txt /sys/kernel/realtime
readfile security/seccomp-actions.txt /proc/sys/kernel/seccomp/actions_avail
readfile security/selinux-enforce.txt /sys/fs/selinux/enforce
if [ -d /sys/fs/pstore ]; then
    capture security/pstore-entries.tsv --source '/sys/fs/pstore directory entries only' ls /sys/fs/pstore
else
    missing_path security/pstore-entries.tsv /sys/fs/pstore
fi
if [ "$SANITIZE" -eq 0 ]; then
    capture security/efi-secure-boot.tsv --source 'EFI SecureBoot and SetupMode public variables (data byte only)' sh -c '
        for name in SecureBoot SetupMode; do
            for file in "/sys/firmware/efi/efivars/$name-"*; do
                [ -f "$file" ] || continue
                [ -r "$file" ] || exit 77
                value=$(od -An -t u1 -j 4 -N 1 "$file") || exit
                printf "%s\t%s\n" "$name" "$value"
            done
        done'
fi

collect_updates() {
    for manager in swupdate rauc mender mender-update aktualizr ostree; do
        if have "$manager"; then
            capture "updates/$manager-path.txt" --source "command -v $manager" sh -c 'command -v "$1"' sh "$manager"
            capture "updates/$manager-version.txt" --stderr-output "$manager" --version
        else
            record "updates/$manager-path.txt" missing_command - "$manager"
        fi
    done
    if [ "$SANITIZE" -eq 1 ]; then
        omit updates/configuration.tsv 'excluded by --sanitize'
        omit updates/status.txt 'excluded by --sanitize'
        return
    fi
    if have rauc || [ -d /etc/rauc ] || [ -d /usr/lib/rauc ]; then
        config_found=no
        for file in /etc/rauc/system.conf /run/rauc/system.conf /usr/lib/rauc/system.conf; do
            [ -f "$file" ] || continue
            config_found=yes
            capture updates/rauc-config.tsv --source "$file (system and slot allowlist)" awk '
                /^[[:space:]]*\[/ {section=$0; sub(/^[[:space:]]*\[/,"",section); sub(/\].*/,"",section); next}
                /^[[:space:]]*(#|;|$)/ {next}
                {i=index($0,"="); if(!i) next; key=substr($0,1,i-1); value=substr($0,i+1)
                 gsub(/^[[:space:]]+|[[:space:]]+$/,"",key); sub(/^[[:space:]]+/,"",value)
                 if((section=="system" && key~/^(compatible|bootloader|bundle-formats|boot-attempts|boot-attempts-primary|activate-installed|statusfile|data-directory)$/) ||
                    (section~/^slot\./ && key~/^(device|type|bootname|parent|readonly|allow-mounted|install-same|resize|region-start|region-size|description)$/))
                    print section "\t" key "\t" value}
            ' "$file"
            break
        done
        [ "$config_found" = yes ] || missing_path updates/rauc-config.tsv /etc/rauc/system.conf
        # Query the already-running service without D-Bus activation.
        if have busctl; then
            capture updates/rauc-dbus.txt busctl --system --auto-start=no call \
                de.pengutronix.rauc / de.pengutronix.rauc.Installer GetSlotStatus
            if [ -s "$OUT/updates/rauc-dbus.txt" ]; then
                capture updates/rauc-boot-slot.txt busctl --system --auto-start=no get-property \
                    de.pengutronix.rauc / de.pengutronix.rauc.Installer BootSlot
                capture updates/rauc-primary.txt busctl --system --auto-start=no call \
                    de.pengutronix.rauc / de.pengutronix.rauc.Installer GetPrimary
            fi
        else
            record updates/rauc-dbus.txt missing_command - 'busctl (no-auto-start RAUC status)'
        fi
        capture_rauc_analysis
        if [ -d /run/rauc/slots ]; then
            capture updates/rauc-slot-links.tsv --source 'RAUC runtime slot links' sh -c '
                for file in /run/rauc/slots/*/*; do
                    [ -L "$file" ] && printf "%s\t%s\n" "$file" "$(readlink "$file")"
                done
                exit 0'
        fi
    else
        na updates/rauc-slots.tsv 'RAUC installation not detected'
    fi
    if have ostree; then capture updates/ostree-status.txt ostree admin status; fi
    if have swupdate || [ -f /etc/sw-versions ]; then
        readfile updates/swupdate-components.txt /etc/sw-versions
        capture updates/swupdate-runtime.tsv --source 'presence of SWUpdate local sockets' sh -c '
            for path in /run/sockinstctrl /run/swupdateprog /tmp/sockinstctrl /tmp/swupdateprog; do
                [ -S "$path" ] && printf "%s\n" "$path"
            done
            exit 0'
    fi
    if have aktualizr || [ -d /etc/sota ] || [ -d /usr/lib/sota ]; then
        capture updates/aktualizr-config-files.txt --source 'Aktualizr configuration filenames only' sh -c '
            for path in /etc/sota/conf.d/*.toml /usr/lib/sota/conf.d/*.toml /etc/sota/sota.toml; do
                [ -f "$path" ] && printf "%s\n" "$path"
            done
            exit 0'
    fi
    if have mender-update; then
        capture updates/mender-artifact.txt mender-update show-artifact
    elif have mender; then
        capture updates/mender-artifact.txt mender show-artifact
    fi
    sensitive_file updates/mender-device-type.txt /var/lib/mender/device_type
    capture_custom_updates
    capture updates/integration.tsv --source 'known framework config and state paths (filenames only)' sh -c '
        for file in /etc/swupdate.cfg /etc/swupdate/conf.d /run/swupdate* /var/lib/swupdate \
            /etc/mender/mender.conf /var/lib/mender/device_type /etc/sota /var/sota /usr/lib/sota /ostree/deploy; do
            [ -e "$file" ] && printf "%s\n" "$file"
        done
        exit 0'
    if [ "${INIT_NAME}" = systemd ]; then
        capture updates/services.tsv --source 'systemd status properties for known update services' systemctl show \
            -p Id -p LoadState -p ActiveState -p SubState -p UnitFileState \
            rauc.service swupdate.service mender-client.service mender-updated.service aktualizr.service ostree-remount.service
    fi
}
collect_failed_logs() {
    [ "$INIT_NAME" = systemd ] || { na logs/failed-services.txt 'PID 1 is not systemd'; return; }
    [ -s "$OUT/services/failed.txt" ] || return 0
    capture logs/failed-services.txt --source 'journalctl current boot (50 entries each, up to 20 failed units)' sh -c '
        command -v journalctl >/dev/null || exit 78
        awk '"'"'$1~/^[A-Za-z0-9_.@:-]+\.service$/ {print $1; if(++n==20) exit}'"'"' "$1" |
            while IFS= read -r unit; do
                printf "\n[%s]\n" "$unit"
                journalctl -b -u "$unit" -n 50 --no-pager || exit
            done' sh "$OUT/services/failed.txt"
}
collect_services() {
    if [ -d /etc/init.d ]; then capture services/init-scripts.txt ls /etc/init.d; fi
    if have rc-status; then sensitive services/openrc.txt rc-status -a; fi
    if [ "$SANITIZE" -eq 0 ] && [ -d /etc/rcS.d ]; then
        capture services/sysv-enablement.txt --source 'SysV runlevel links' sh -c '
            for dir in /etc/rc?.d; do
                [ -d "$dir" ] || continue
                for file in "$dir"/[SK][0-9]*; do
                    [ -L "$file" ] && printf "%s\n" "$file"
                done
            done
            exit 0'
    fi
    if [ "$SANITIZE" -eq 1 ]; then
        omit services/definitions.tsv 'excluded by --sanitize'
        omit services/systemd.txt 'runtime service identities excluded by --sanitize'
        return
    fi
    capture services/definitions.tsv --partial-output --source 'systemd units/drop-ins with selected dependency and executable properties' sh -c '
        for dir in /etc/systemd/system /run/systemd/system /usr/local/lib/systemd/system /usr/lib/systemd/system /lib/systemd/system; do
            [ -d "$dir" ] || continue
            if [ "$dir" = /lib/systemd/system ] && [ -d /usr/lib/systemd/system ] &&
                [ "$(cd "$dir" && pwd -P)" = "$(cd /usr/lib/systemd/system && pwd -P)" ]; then continue; fi
            find "$dir" -maxdepth 2 \( -type f -o -type l \) -print |
                while IFS= read -r file; do
                    case "$file" in *.service|*.socket|*.timer|*.d/*.conf) ;; *) continue ;; esac
                    case "$dir" in /etc/*|/usr/local/*) origin=local_override_or_custom ;; /run/*) origin=runtime_definition ;; *) origin=distribution_path ;; esac
                    if [ -L "$file" ]; then printf "%s\t%s\tlink\t%s\n" "$origin" "$file" "$(readlink "$file")"; continue; fi
                    printf "%s\t%s\n" "$origin" "$file"
                    awk -v file="$file" -v origin="$origin" '"'"'
                        /^[[:space:]]*(Requires|Wants|Requisite|BindsTo|PartOf|Conflicts|After|Before|WantedBy|RequiredBy|Triggers|Service|OnCalendar|OnBootSec|OnUnitActiveSec|Persistent|Type)=/ {
                            print origin "\t" file "\t" $0
                        }
                        /^[[:space:]]*ExecStart=/ {
                            sub(/^[[:space:]]*ExecStart=[-+!:@|]*/,"")
                            if($1~/^\/[A-Za-z0-9_\/.@+-]+$/) print origin "\t" file "\t" "Executable=" $1
                        }
                    '"'"' "$file"
                done
        done'
    if [ "$BASE_DISTRO" = debian ] && have dpkg-query; then
        capture services/package-owners.txt --partial-output --source 'DPKG ownership of original and merged-/usr unit/executable paths' sh -c '
            command -v xargs >/dev/null || exit 78
            command -v sort >/dev/null || exit 78
            paths=$(awk -F "\t" '"'"'
                NF>=2 && $2~/^\/(lib|usr|etc|opt)\// && !seen[$2]++ {print $2}
                $3~/^Executable=\// {p=substr($3,12); if(!seen[p]++) print p}
            '"'"' "$1") || exit
            owners=$(printf "%s\n" "$paths" | while IFS= read -r path; do
                case "$path" in
                    /usr/local/*|/opt/*|"") continue ;;
                    /usr/lib/*|/usr/bin/*|/usr/sbin/*) printf "%s\n" "${path#/usr}" ;;
                    /lib/*|/bin/*|/sbin/*) printf "/usr%s\n" "$path" ;;
                esac
                printf "%s\n" "$path"
                if [ -L "$path" ]; then readlink -f "$path" || :; fi
            done | sort -u | xargs -n 150 dpkg-query -S 2>&1)
            rc=$?
            case "$rc" in 0|123) ;; *) printf "%s\n" "$owners" >&2; exit "$rc" ;; esac
            printf "%s\n" "$owners" | awk '"'"'
                /^[^:]+(:[A-Za-z0-9,-]+)?: \// || /^((local )?diversion (by [^ ]+ )?(from|to):) \// {print; next}
                /^dpkg-query: no path found matching pattern / {next}
                NF {print > "/dev/stderr"; warn=1}
                END {if(warn) exit 1}'"'"'
            result=$?
            printf "%s\n" "$paths" | awk '"'"'/^\/(usr\/local|opt)\// {print "local_path	" $0}'"'"'
            exit "$result"
        ' sh "$OUT/services/definitions.tsv"
    fi
    if [ "$INIT_NAME" = systemd ]; then
        capture services/running.txt systemctl list-units --type=service --state=running --no-pager --no-legend --plain
        capture services/unit-files.txt systemctl list-unit-files --type=service,socket,timer --no-pager --no-legend
        capture services/enabled.tsv --source 'systemd unit-file enablement states' awk 'NF>=2 {print $1 "\t" $2}' "$OUT/services/unit-files.txt"
        capture services/timers.txt systemctl list-timers --all --no-pager --no-legend
        capture services/sockets.txt systemctl list-sockets --all --no-pager --no-legend
        capture services/failed.txt systemctl list-units --type=service --state=failed --no-pager --no-legend --plain
        if [ "$RUNTIME" -eq 1 ]; then
            capture performance/service-resources.tsv --source 'systemd-cgtop single snapshot' systemd-cgtop --batch --iterations=1
        fi
    else
        na services/systemd.txt 'PID 1 is not systemd; init scripts and processes are alternative evidence'
    fi
    for executable in docker podman containerd crio runc lxc-ls nginx lighttpd dropbear ssh; do
        have "$executable" || continue
        case "$executable" in
            dropbear|ssh) version_option=-V ;;
            nginx|lighttpd) version_option=-v ;;
            *) version_option=--version ;;
        esac
        capture "software/$executable-version.txt" --stderr-output "$executable" "$version_option"
    done
    # Query known local control sockets only, skipping engines which could
    # initialize storage as a side effect of CLI startup.
    if [ "$RUNTIME" -eq 1 ] && [ -S /run/docker.sock ]; then
        capture services/docker-containers.tsv docker -H unix:///run/docker.sock ps -a --format '{{.Names}}\t{{.Image}}\t{{.State}}'
    fi
    if [ "$RUNTIME" -eq 1 ] && [ -S /run/containerd/containerd.sock ]; then
        capture services/containerd-namespaces.txt ctr --address /run/containerd/containerd.sock namespaces list -q
        capture services/containerd-containers.tsv --source 'local containerd namespace/container listings' sh -c '
            while IFS= read -r ns; do
                [ -n "$ns" ] || continue
                printf "\n[%s]\n" "$ns"
                ctr --address /run/containerd/containerd.sock --namespace "$ns" containers list || exit
            done < "$1"' sh "$OUT/services/containerd-namespaces.txt"
    fi
    if [ "$RUNTIME" -eq 1 ] && [ -S /run/podman/podman.sock ]; then
        capture services/podman-containers.tsv podman --remote --url unix:///run/podman/podman.sock ps -a --format '{{.Names}}\t{{.Image}}\t{{.State}}'
    fi
}

INIT_NAME=$(cat "$OUT/system/init.txt")
if [ "$MODE" = full ]; then collect_services; else omit services/systemd.txt 'requires --full'; fi
if [ "$MODE" = full ]; then collect_updates; else omit updates/status.txt 'requires --full'; fi

collect_yocto() {
    capture yocto/build.tsv --source 'known Yocto image/release fields from on-target files' sh -c '
        for file in /etc/build /etc/yocto-version /etc/oe-release /etc/openembedded-release /etc/poky-release \
            /etc/image-version /etc/firmware-version /etc/machine /usr/share/buildinfo; do
            [ -f "$file" ] || continue
            if [ ! -r "$file" ]; then printf "Permission denied: %s\n" "$file" >&2; continue; fi
            awk -v file="$file" '"'"'
                /^[ \t]*(DISTRO|DISTRO_VERSION|MACHINE|IMAGE_BASENAME|IMAGE_NAME|IMAGE_VERSION|YOCTO_VERSION|BUILD_ID|BUILDNAME|BUILD_TIMESTAMP|DATETIME|TIMESTAMP|FIRMWARE_VERSION|LAYERSERIES_CORENAMES|METADATA_REVISION|METADATA_BRANCH|VERSION|VERSION_ID|ID)[ \t]*=/ ||
                /^[ \t]*meta[-A-Za-z0-9_.\/]*[ \t]+[A-Za-z0-9_.\/-]+:[0-9a-fA-F]+[ \t]*$/ ||
                (file~/\/(yocto-version|image-version|firmware-version|machine)$/ && NR==1 && /^[A-Za-z0-9 _.-]+$/) {
                    print file "\t" $0
                }
            '"'"' "$file"
        done'
    if [ "$SANITIZE" -eq 1 ]; then
        omit yocto/feeds.tsv 'excluded by --sanitize'
    else
        capture yocto/feeds.tsv --source 'OPKG feeds and selected RPM repository fields' sh -c '
            for file in /etc/opkg.conf /etc/opkg/*.conf /etc/yum.repos.d/*.repo /etc/dnf/repos.d/*.repo; do
                [ -f "$file" ] || continue
                awk -v file="$file" '"'"'
                    /^[[:space:]]*src(\/gz)?[[:space:]]/ || /^(baseurl|metalink|mirrorlist|enabled|gpgcheck|repo_gpgcheck|gpgkey)[[:space:]]*=/ {
                        gsub(/:\/\/[^\/ \t@]+@/,"://"); gsub(/[?#][^ \t]*/,""); print file "\t" $0
                    }'"'"' "$file"
            done'
    fi
    if [ ! -s "$OUT/yocto/artifacts.tsv" ]; then
        record yocto/published-metadata.tsv missing_file - 'no on-target buildhistory, image manifest or SBOM in searched locations'
    elif [ "$SANITIZE" -eq 0 ]; then
        capture yocto/published-metadata.tsv --source 'published manifest package rows and buildhistory revision fields' sh -c '
            while IFS= read -r path; do
                case "$path" in
                    *.spdx) awk -v f="$path" '"'"'/^(SPDXVersion|DataLicense|PackageName|PackageVersion):[[:space:]]+[A-Za-z0-9._+~:-]+[[:space:]]*$/ {print f "\t" $0}'"'"' "$path" ;;
                    *.manifest) awk -v f="$path" '"'"'NF>=2 && NF<=4 && /^[A-Za-z0-9][A-Za-z0-9.+_:-]*[ \t]/ &&
                        $0!~/[^A-Za-z0-9.+_~:\t -]/ {print f "\t" $0}'"'"' "$path" ;;
                    */buildhistory)
                        for file in "$path/metadata-revs" "$path/latest" "$path"/images/*/*/*/image-info.txt; do
                            [ -f "$file" ] && [ -r "$file" ] && [ ! -L "$file" ] || continue
                            awk -v f="$file" '"'"'/^(DISTRO|DISTRO_VERSION|MACHINE|IMAGE_BASENAME|BUILD_ID|BUILDNAME|DATETIME) ?=/ ||
                              /^(meta[-A-Za-z0-9_.\/]*[[:space:]]*=|[0-9a-f]{40}[[:space:]])/ {print f "\t" $0}'"'"' "$file"
                        done ;;
                esac
            done < "$1"' sh "$OUT/yocto/artifacts.tsv"
    fi
}
if [ "$YOCTO" = detected ]; then
    collect_yocto
    if [ "$BASE_DISTRO" != debian ] && [ "$MODE" = full ] && have apt-cache && [ "$SANITIZE" -eq 0 ]; then
        collect_apt
    fi
elif [ "$BASE_DISTRO" = debian ]; then
    na yocto/build.tsv 'Debian base detected and no Yocto build markers'
else
    record yocto/build.tsv missing_file - 'no explicit Yocto or OpenEmbedded build evidence'
fi

if [ "$BUILD_HOST" -eq 1 ]; then
    collect_build_host
    if [ -n "$BUILD_DIR$PROJECT_DIR" ]; then assess_yocto_prerequisites; fi
fi
if [ "$BUILD_HOST" -eq 1 ] || [ "$YOCTO" = detected ]; then collect_build_correlation; fi
capture_libc_analysis
collect_clock
collect_storage_media
if [ "$SANITIZE" -eq 0 ] && [ -r "$OUT/storage/mount-layout.tsv" ]; then
    capture_storage_analysis
fi

if [ "$RUNTIME" -eq 1 ]; then
    printf '%s\n' 'Collecting runtime snapshot...'
    readfile performance/uptime.txt /proc/uptime
    readfile performance/loadavg.txt /proc/loadavg
    readfile performance/cpu-stat.txt /proc/stat
    readfile performance/vmstat.txt /proc/vmstat
    readfile performance/diskstats.txt /proc/diskstats
    readfile performance/network-dev.txt /proc/net/dev
    readfile performance/file-nr.txt /proc/sys/fs/file-nr
    for resource in cpu memory io; do
        readfile "performance/pressure-$resource.txt" "/proc/pressure/$resource"
    done
    readfile performance/cgroups.txt /proc/cgroups
    readfile performance/pid1-limits.txt /proc/1/limits
    if [ "$SANITIZE" -eq 0 ]; then
        capture performance/processes.txt --source '/proc/[PID]/status (no argv or environment)' sh -c '
            awk '"'"'/^Name:/ {name=$2} /^State:/ {state=$2} /^Pid:/ {pid=$2} /^PPid:/ {ppid=$2}
                /^Uid:/ {uid=$2; print pid "\t" ppid "\t" uid "\t" state "\t" name}'"'"' /proc/[0-9]*/status'
    else
        omit performance/processes.txt 'excluded by --sanitize'
    fi
    sensitive performance/boot-time.txt systemd-analyze time
    sensitive performance/boot-blame.txt systemd-analyze blame
    for zone in /sys/class/thermal/thermal_zone*; do
        [ -d "$zone" ] || continue
        name=${zone##*/}
        readfile "performance/$name-type.txt" "$zone/type"
        readfile "performance/$name-temp.txt" "$zone/temp"
    done
    for policy in /sys/devices/system/cpu/cpufreq/policy*; do
        [ -d "$policy" ] || continue
        name=${policy##*/}
        for item in scaling_governor scaling_cur_freq scaling_min_freq scaling_max_freq; do
            readfile "performance/$name-$item.txt" "$policy/$item"
        done
    done
    readfile performance/power-states.txt /sys/power/state
fi

if [ "$CONFIG" -eq 1 ]; then
    printf '%s\n' 'Collecting selected configuration (private)...'
    capture config/fstab.txt --source '/etc/fstab (source, mount, type and flags)' awk '
        /^[[:space:]]*#/ || NF<4 {next}
        {n=split($4,a,","); flags=""; for(i=1;i<=n;i++) if(a[i] ~ /^(ro|rw|noauto|nofail|nodev|noexec|nosuid|defaults)$/) flags=flags (flags?",":"") a[i]
         gsub(/:\/\/[^\/[:space:]@]+@/,"://",$1); sub(/[?#].*/,"",$1)
         print $1,$2,$3,flags}' /etc/fstab
    capture config/crypttab.txt --source '/etc/crypttab (name and source only)' awk '!/^[[:space:]]*#/ && NF>1 {print $1,$2}' /etc/crypttab
    readfile config/modules.txt /etc/modules
    readfile config/sysctl-conf.txt /etc/sysctl.conf
    readfile config/nsswitch.txt /etc/nsswitch.conf
    readfile config/hosts.txt /etc/hosts
    # Do not recursively copy /etc, SSH keys, shadow files, or credentials.
    for dir in systemd/system udev/rules.d modprobe.d sysctl.d init.d; do
        [ -d "/etc/$dir" ] || continue
        name=$(printf '%s' "$dir" | tr / -)
        capture "config/$name-list.txt" ls -l "/etc/$dir"
    done
fi

if [ "$LOGS" -eq 1 ]; then
    printf '%s\n' 'Collecting recent logs (private)...'
    capture logs/dmesg.txt --source 'dmesg (last 1000 lines)' sh -c '
        { dmesg; printf "INVENTORY_EXIT %s\n" "$?"; } |
        awk '"'"'/^INVENTORY_EXIT / {rc=$2; next}
            {lines[++n%1000]=$0} END {for(i=(n>1000?n-999:1);i<=n;i++) print lines[i%1000]; exit rc}'"'"''
    [ "$MODE" != full ] || collect_failed_logs
    capture logs/journal.txt journalctl -b -n 1000 --no-pager
    for logfile in messages syslog kern.log; do
        [ -r "/var/log/$logfile" ] || continue
        capture "logs/$logfile.txt" tail -n 1000 "/var/log/$logfile"
    done
    # Only list crash logs; no crash dumps or binary memory contents.
    if [ -d /sys/fs/pstore ]; then
        capture logs/pstore-list.txt ls -l /sys/fs/pstore
    fi
fi

# Generate JSON using only POSIX awk (no Python, jq or additional runtime).
# Text fields are fixed metadata; normalize summary fields to printable ASCII.
summary_value() {
    file=$OUT/$1
    if [ "${2-}" = version ] && [ ! -s "$file" ]; then
        file=$file.stderr
    fi
    if [ -s "$file" ]; then
        awk '/[^[:space:]]/ {gsub(/[^ -~]/,"?"); print substr($0,1,300); found=1; exit}
            END {if(!found) print "unavailable"}' "$file"
    else printf 'unavailable\n'; fi
}
has_rows() {
    [ -s "$1" ] && awk 'NR==2 {rows=1; exit} END {exit !rows}' "$1"
}

report_build_host() {
    printf '\n## Build host\n\n'
    if [ -s "$OUT/build-host/cpu-topology.txt" ]; then
        awk '/^(Architecture|CPU\(s\)|Model name|Thread\(s\) per core|Core\(s\) per socket|Socket\(s\)|Virtualization|Hypervisor vendor):/ {
            print "    " $0
        }' "$OUT/build-host/cpu-topology.txt"
    fi
    if [ -s "$OUT/build-host/platform.tsv" ]; then
        awk -F '\t' '$1~/^(sys_vendor|product_name|board_name|numa[0-9]+|node[0-9]+|kvm_device|kvm_access)$/ {
            printf "    %s  %s\n",$1,$2
        }' "$OUT/build-host/platform.tsv"
    fi
    if [ -s "$OUT/build-host/memory.txt" ]; then
        awk '/^(MemTotal|MemAvailable|SwapTotal|SwapFree):/ {print "    " $0}' "$OUT/build-host/memory.txt"
    fi
    for resource in cpu memory io; do
        path=build-host/pressure-$resource.txt
        if [ -s "$OUT/$path" ]; then
            awk -v resource="$resource" '$1=="some" || $1=="full" {
                printf "    %s pressure (%s)  %s %s %s\n", resource,$1,$2,$3,$4
            }' "$OUT/$path"
        fi
    done
    if [ -s "$OUT/build-host/process-limits.txt" ]; then
        printf '\n### Inherited resource limits\n\n'
        awk '/^Max (file size|open files|processes|locked memory|stack size) / {print "    " $0}' "$OUT/build-host/process-limits.txt"
        printf '\n[All inherited process limits](build-host/process-limits.txt)\n'
    fi
    printf '\n### Development tools\n\n'
    awk -F '\t' '$1~/^build-host\/.*-version\.txt$/ && $2~/^(ok|warning)$/ {print $1 "\t" $4}' "$MANIFEST" |
        while IFS="$(printf '\t')" read -r path source; do
            printf '    %s  %s\n' "$(summary_value "$path" version)" "${source#PATH executable: }"
        done
    if [ -s "$OUT/build-host/bitbake-path.txt" ]; then
        printf '    BitBake  %s\n' "$(summary_value build-host/bitbake-path.txt)"
    else
        printf '\nBitBake can be provided by a configured build environment.\n'
    fi
    if has_rows "$OUT/build-host/yocto-prerequisites.tsv"; then
        printf '\n### Yocto host prerequisites\n\n'
        awk -F '\t' 'NR>1 && $5=="no_rule" {printf "    %s: no local requirements rule\n",$1; next}
            NR>1 {printf "    %s  %s  observed=%s  minimum=%s  %s\n",$1,$2,$3,$4,$5}' "$OUT/build-host/yocto-prerequisites.tsv"
        printf '\nVersion checks describe the current PATH. Effective build tools: unavailable.\n'
    fi
    if has_rows "$OUT/build-host/yocto-host-distribution.tsv"; then
        printf '\nDocumented host distribution support\n\n'
        awk -F '\t' 'NR>1 {printf "    %s  %s %s  %s\n",$1,$2,$3,$4}' "$OUT/build-host/yocto-host-distribution.tsv"
    fi
    for manager in docker podman; do
        if [ -f "$OUT/build-host/$manager-containers.tsv" ]; then
            awk -F '\t' -v tool="$manager" '$1=="build-host/" tool "-containers.tsv" {
                printf "\n%s local container query: %s\n",tool,$2
            }' "$MANIFEST"
            if [ -s "$OUT/build-host/$manager-storage.txt" ]; then
                printf '    Storage root  %s\n' "$(summary_value "build-host/$manager-storage.txt")"
            fi
            for kind in containers images volumes; do
                if [ -s "$OUT/build-host/$manager-$kind.tsv" ]; then
                    printf '%s\n' "- [Recorded $manager $kind](build-host/$manager-$kind.tsv)"
                fi
            done
        fi
    done
    if [ -s "$OUT/build-host/build-capacity.txt" ] || has_rows "$OUT/storage/filesystem-capacity.tsv"; then
        printf '\n### Storage capacity\n\n'
        if [ -s "$OUT/build-host/build-capacity.txt" ]; then
            awk '{print "    " $0}' "$OUT/build-host/build-capacity.txt"
            if [ -s "$OUT/build-host/build-inodes.txt" ]; then printf '\n[Build filesystem inodes](build-host/build-inodes.txt)\n'; fi
        else
            printf 'See [filesystem capacity](storage/filesystem-capacity.tsv) for host filesystem measurements.\n'
        fi
        if [ -s "$OUT/build-host/cache-kib.txt" ]; then
            printf '\nCache usage in KiB\n\n'
            awk '{print "    " $0}' "$OUT/build-host/cache-kib.txt"
        fi
    fi
    if [ -n "$PROJECT_DIR$BUILD_DIR" ]; then
        printf '\n### Project and configured build\n\n'
        if [ -s "$OUT/build-host/project-config.tsv" ]; then
            printf '[Static configuration evidence](build-host/project-config.tsv)\n\n'
        fi
        if has_rows "$OUT/build-host/project-summary.tsv"; then
            awk -F '\t' '
                BEGIN {
                    label["observed"]="Observed checkouts and layers"
                    label["layer_declaration"]="Layer release declarations"
                    label["kas_declaration"]="Declared kas settings"
                    label["static_build"]="Static BitBake settings"
                }
                NR>1 {
                    if($1!=scope) {printf "\n%s\n\n",label[$1]; scope=$1}
                    printf "    %s  %s",$2,$3
                    if($2=="repository") printf "  %s  %s  %s",$4,$5,$6
                    if($7!="-") printf "  [%s]",$7
                    print ""
                }' "$OUT/build-host/project-summary.tsv"
        fi
        if has_rows "$OUT/build-host/repository-discovery.tsv"; then printf '\n[Repository discovery sources](build-host/repository-discovery.tsv)\n'; fi
        if has_rows "$OUT/build-host/layer-discovery.tsv"; then printf '\n[Layer discovery sources](build-host/layer-discovery.tsv)\n'; fi
        if has_rows "$OUT/build-host/kas-config.tsv"; then
            printf '\n[kas includes, revisions and layers](build-host/kas-config.tsv)\n'
        fi
        if has_rows "$OUT/build-host/build-settings.tsv"; then
            printf '\n[Static build settings and resolved paths](build-host/build-settings.tsv)\n'
            printf '\nEffective BitBake configuration: unavailable.\n'
        fi
        if has_rows "$OUT/build-host/layers.tsv"; then printf '\n[Layer declarations and dependencies](build-host/layers.tsv)\n'; fi
        if [ -s "$OUT/yocto/artifacts.tsv" ]; then printf '\n[Artifact, manifest and SBOM paths](yocto/artifacts.tsv)\n'; fi
        if has_rows "$OUT/yocto/artifact-search.tsv"; then
            printf '\n[Configured artifact search results](yocto/artifact-search.tsv)\n'
            awk -F '\t' 'NR>1 && $3!="found" {printf "    %s  %s  %s\n",$1,$2,$3}' "$OUT/yocto/artifact-search.tsv"
        fi
        if has_rows "$OUT/system/build-correlation.tsv"; then
            printf '\n[Build and image identifiers](system/build-correlation.tsv). Deployment provenance requires independent evidence.\n'
        fi
    fi
    awk -F '\t' '$1~/^build-host\// && $2!~/^(ok|empty|warning|not_applicable|omitted)$/ {
        if(!n++) print "\n### Build-host collection limitations\n"
        printf "- %s: %s\n",$1,$2
    }' "$MANIFEST"
}
{
    printf 'architecture\t%s\n' "$(summary_value system/architecture.txt)"
    printf 'kernel_release\t%s\n' "$(summary_value system/kernel-release.txt)"
    printf 'cpu_threads\t%s\n' "$(if [ -r "$OUT/hardware/cpuinfo.txt" ]; then awk '/^processor[[:space:]]*:/ {n++} END {if(n) print n; else print "unavailable"}' "$OUT/hardware/cpuinfo.txt"; else printf unavailable; fi)"
    printf 'memory_total_kib\t%s\n' "$(if [ -r "$OUT/hardware/meminfo.txt" ]; then awk '/^MemTotal:/ {print $2; found=1} END {if(!found) print "unavailable"}' "$OUT/hardware/meminfo.txt"; else printf unavailable; fi)"
    printf 'board_model\t%s\n' "$(summary_value devicetree/model.txt)"
    printf 'init\t%s\n' "$(summary_value system/init.txt)"
    printf 'boot_type\t%s\n' "$(summary_value system/boot-type.txt)"
    pretty=$(release_value PRETTY_NAME)
    printf 'os\t%s\n' "${pretty:-unavailable}"
    for field in name id id_like version version_id version_codename build_id image_id image_version; do
        value=$(release_value "$(printf '%s' "$field" | tr '[:lower:]' '[:upper:]')")
        printf 'distribution_%s\t%s\n' "$field" "${value:-unavailable}"
    done
    printf 'base_distribution\t%s\n' "$BASE_DISTRO"
    printf 'base_version\t%s\n' "$BASE_VERSION"
    printf 'package_management\t%s\n' "${PACKAGE_MANAGERS:-none_detected}"
    for table in system/build-identification.tsv system/libc-identification.tsv; do
        [ -r "$OUT/$table" ] && awk -F '\t' 'NR>1 {print $1 "\t" $2}' "$OUT/$table"
    done
    printf 'libc\t%s\n' "$(summary_value system/libc.txt)"
    init_version=unavailable
    if awk -F '\t' '$1=="system/init-version.txt" && $2~/^(ok|warning)$/ {found=1} END {exit !found}' "$MANIFEST"; then
        init_version=$(summary_value system/init-version.txt version)
    fi
    printf 'init_version\t%s\n' "$init_version"
    printf 'soc\t%s\n' "$(summary_value hardware/soc-id.txt)"
    printf 'firmware_version\t%s\n' "$(summary_value system/release-firmware-version.txt)"
    printf 'yocto_evidence\t%s\n' "$YOCTO"
    if [ -r "$OUT/system/clock-assessment.tsv" ]; then
        awk -F '\t' '$1=="clock_warning" {warning=1}
            END {print "clock_reliability\t" (warning?"build_date_conflict":"no_build_date_conflict_observed")}' "$OUT/system/clock-assessment.tsv"
    fi
    printf 'privileged\t%s\n' "$PRIVILEGED"
} > "$OUT/summary.tsv" || die "cannot write summary"

INVENTORY_PROJECT_SUMMARY="$OUT/build-host/project-summary.tsv" awk -F '\t' -v version="$VERSION" -v stamp="$STAMP" -v mode="$MODE" \
    -v sanitized="$SANITIZE" -v runtime="$RUNTIME" -v logs="$LOGS" -v config="$CONFIG" -v bootenv="$BOOT_ENV" \
    -v buildhost="$BUILD_HOST" -v buildusage="$BUILD_USAGE" -v devicetree="$DEVICE_TREE" -v health="$STORAGE_HEALTH" \
    'function q(s, i,c,r) {
        r="\""; for(i=1;i<=length(s);i++){c=substr(s,i,1); if(c=="\\" || c=="\"") r=r "\\" c; else if(c=="\t") r=r "\\t"; else if(c=="\r") r=r "\\r"; else if(c=="\n") r=r "\\n"; else if(c ~ /[[:cntrl:]]/) r=r "?"; else r=r c} return r "\""
    }
    function print_project(file,   line,f,separator,sources,i,n) {
        if((getline line < file)<=0) {close(file); return}
        while((getline line < file)>0) {
            if(separator=="") printf "  \"project\": ["
            split(line,f,FS)
            printf "%s\n    {\"scope\":%s,\"field\":%s,\"value\":%s",separator,q(f[1]),q(f[2]),q(f[3])
            if(f[2]=="repository") printf ",\"head\":%s,\"branch\":%s,\"working_tree\":%s",q(f[4]),q(f[5]),q(f[6])
            if(f[7]!="-") {
                n=split(f[7],sources,",")
                printf ",\"sources\":["
                for(i=1;i<=n;i++) printf "%s%s",(i>1?",":""),q(sources[i])
                printf "]"
            }
            printf "}"
            separator=","
        }
        close(file)
        if(separator!="") printf "\n  ],\n"
    }
    BEGIN {
        printf "{\n  \"schema_version\": 3,\n  \"script_version\": %s,\n  \"collected_utc\": %s,\n  \"mode\": %s,\n",q(version),q(stamp),q(mode)
        printf "  \"options\": {\"reduced_collection\": %s, \"runtime\": %s, \"logs\": %s, \"config\": %s, \"boot_env\": %s, \"build_host\": %s, \"build_usage\": %s, \"device_tree_requested\": %s, \"storage_health\": %s},\n",sanitized?"true":"false",runtime?"true":"false",logs?"true":"false",config?"true":"false",bootenv?"true":"false",buildhost?"true":"false",buildusage?"true":"false",devicetree?"true":"false",health?"true":"false"
        printf "  \"system\": {"
    }
    FILENAME==ARGV[1] {
        printf "%s\n    %s: %s",n++?",":"",q($1),q($2); next
    }
    FNR==1 {printf "\n  },\n"; print_project(ENVIRON["INVENTORY_PROJECT_SUMMARY"]); printf "  \"evidence\": ["; next}
    {printf "%s\n    {\"path\": %s, \"status\": %s, \"exit_code\": %s, \"source\": %s, \"duration_seconds\": %s, \"stderr\": %s}",m++?",":"",q($1),q($2),$3=="-"?"null":$3,q($4),$5=="-"?"null":$5,$6=="-"?"null":q($6)}
    END {printf "\n  ]\n}\n"}' "$OUT/summary.tsv" "$MANIFEST" > "$OUT/inventory.json" ||
    die "could not generate JSON"

{
    printf '# Linux system inventory\n\n'
    printf 'Collected (UTC): %s\n\nScript version: %s | Mode: %s\n\n' "$STAMP" "$VERSION" "$MODE"
    if [ "$SANITIZE" -eq 1 ]; then
        printf '**Reduced collection:** likely sensitive sources omitted; review before sharing.\n\n'
    else
        printf '**Private data:** evidence may include identifiers, configuration or secrets; review before sharing.\n\n'
    fi
    printf '## Static system information\n\n'
    awk -F '\t' '{printf "    %-27s %s\n",$1,$2}' "$OUT/summary.tsv"
    if [ -s "$OUT/yocto/build.tsv" ]; then
        printf '\nPublished Yocto build fields\n\n'
        awk 'NR<=20 {printf "    %s\n",$0}' "$OUT/yocto/build.tsv"
    fi
    printf '\n## Kernel overview\n\n'
    awk -F '\t' '$1=="kernel/config.txt" {printf "Configuration source and status: %s (%s)\n",$4,$2}' "$MANIFEST"
    if [ -s "$OUT/kernel/capabilities.txt" ]; then
        awk '/^(# )?CONFIG_(PREEMPT|HZ[=_]|HIGH_RES_TIMERS|DM_VERITY|PSTORE|SECURITY_LOCKDOWN|SECCOMP)/ {print "    " $0}' "$OUT/kernel/capabilities.txt"
    fi
    printf '\nKernel build settings describe available capabilities. Runtime observations appear below.\n'
    printf '\n## Partition and mount layout\n\n'
    if [ -s "$OUT/storage/layout.tsv" ]; then
        awk -F '\t' '
            NR==1 {printf "    %-19s %-17s %-11s %-14s %-14s %-14s %-9s %-15s %s\n",
                  "Device","Parent","Type","Start bytes","Length bytes","End exclusive","Table","Filesystem","Mounts"; next}
            {printf "    %-19s %-17s %-11s %-14s %-14s %-14s %-9s %-15s %s\n",$1,$2,$3,$5,$6,$7,$11,$12,$17}
        ' "$OUT/storage/layout.tsv"
    fi
    if [ -s "$OUT/storage/uuid-duplicates.tsv" ]; then
        awk -F '\t' 'NR>1 {if(!n++) print "\nDuplicate cached UUIDs\n"; print "    " $1 " " $2 " " $3}' "$OUT/storage/uuid-duplicates.tsv"
    fi
    printf '\nFilesystem IDs and partition table metadata depend on the existing udev cache.\n'
    awk -F '\t' '$1~/^storage\/lvm-(pvs|vgs|lvs)\.tsv$/ && $2!~/^(not_applicable|omitted)$/ {
        if(!n++) print "\n## LVM\n"
        printf "- %s: %s", $1,$2
        if($3!="-") printf " ([output](%s))",$1
        if($6!="-") printf " ([diagnostics](%s))",$6
        print ""
        if($2=="insufficient_permissions" || $2=="partial") limited=1
    } END {
        if(limited) print "\nLVM metadata is incomplete. Privileged execution may be required. See the block relationships and device-mapper evidence where available."
    }' "$MANIFEST"
    if [ -s "$OUT/storage/device-mapper.tsv" ] || [ -s "$OUT/storage/block-relationships.tsv" ]; then
        printf '\n## Block device relationships\n\n'
        for table in device-mapper block-relationships; do
            [ -s "$OUT/storage/$table.tsv" ] && printf '%s [%s](storage/%s.tsv)\n' '-' "$table" "$table"
        done
    fi
    if has_rows "$OUT/storage/filesystem-capacity.tsv"; then
        printf '\n## Filesystem capacity and utilisation\n\n'
        awk -F '\t' 'NR>1 {printf "    %s  %s  used=%s%%  available=%s bytes  available inodes=%s\n",$1,$13,$7,$6,$8}' "$OUT/storage/filesystem-capacity.tsv"
        printf '\n[Byte capacities and partition gaps](storage/filesystem-capacity.tsv)\n'
    fi
    if has_rows "$OUT/storage/overlay-mounts.tsv"; then
        printf '\n## Overlay filesystem architecture\n\n'
        awk -F '\t' 'NR>1 {printf "    %s  upper=%s  backing=%s  %s  %s  slot=%s\n",$1,$3,$5,$7,$8,$9}' "$OUT/storage/overlay-mounts.tsv"
        printf '\n[Lower, upper and work directories](storage/overlay-mounts.tsv)\n'
    fi
    printf '\n## Boot and update architecture\n\n'
    for table in boot/uboot-version.txt boot/barebox-version.txt software/bootloader-packages.tsv boot/configuration.tsv updates/custom-integration.tsv; do
        [ -s "$OUT/$table" ] && printf '[%s](%s)\n\n' "$table" "$table"
    done
    if [ -s "$OUT/boot/root-selection.tsv" ]; then awk '{print "    " $0}' "$OUT/boot/root-selection.tsv"; fi
    if [ -s "$OUT/boot/redundancy.tsv" ]; then
        printf '\nPaired partition labels\n\n'
        awk '{print "    " $0}' "$OUT/boot/redundancy.tsv"
        if [ -r "$OUT/boot/slot-topology.tsv" ]; then printf '\n[Partition sizes and booted root evidence](boot/slot-topology.tsv)\n'; fi
    fi
    awk -F '\t' '$1~/^updates\/.*-(path|status|artifact)\.txt$/ && $2!="missing_command" {print "    " $1 " " $2}' "$MANIFEST"
    if [ -s "$OUT/updates/rauc-config.tsv" ]; then
        printf '\nRAUC slot and bootloader configuration\n\n'
        awk '{print "    " $0}' "$OUT/updates/rauc-config.tsv"
    fi
    if has_rows "$OUT/updates/rauc-slots.tsv"; then
        printf '\nRAUC slot status\n\n'
        awk -F '\t' 'NR>1 {printf "    %s  parent=%s  booted=%s  activated=%s  state=%s  health=%s\n",$1,($3!=""?$3:"-"),$8,$9,$7,$10}' "$OUT/updates/rauc-slots.tsv"
        printf '\n[Slot evidence and installation metadata](updates/rauc-slots.tsv)\n'
    fi
    version_paths=$(awk -F '\t' '$1~/^(software|updates)\/.*-version\.txt$/ && $2~/^(ok|warning)$/ {print $1}' "$MANIFEST")
    if [ -n "$version_paths" ] || [ -s "$OUT/system/busybox.txt" ]; then
        printf '\n## Software versions\n\n'
        if [ -s "$OUT/system/busybox.txt" ]; then
            printf '    %s\n' "$(summary_value system/busybox.txt)"
        fi
        printf '%s\n' "$version_paths" | while IFS= read -r path; do
            [ -n "$path" ] || continue
            value=$(summary_value "$path" version)
            [ "$value" = unavailable ] || printf '    %s  %s\n' "${path##*/}" "$value"
        done
    fi
    hardware_limits=$(awk -F '\t' '$1~/^(devicetree\/|hardware\/(gpio|peripherals|device-bindings)\.)/ &&
        $2~/^(insufficient_permissions|partial|truncated)$/ {print "    " $1 "  " $2}' "$MANIFEST")
    if has_rows "$OUT/devicetree/effective-status.tsv" ||
        has_rows "$OUT/hardware/device-bindings.tsv" || [ -n "$hardware_limits" ]; then
        printf '\n## Hardware support\n\n'
        if has_rows "$OUT/devicetree/effective-status.tsv"; then
            awk -F '\t' 'NR>1 {count[$3]++}
                END {for (state in count) printf "    %-24s %d\n",state,count[state]}' "$OUT/devicetree/effective-status.tsv"
            printf '\n[Effective device tree status](devicetree/effective-status.tsv)\n'
        fi
        if has_rows "$OUT/hardware/device-bindings.tsv"; then
            awk -F '\t' 'NR>1 {n++; if($3=="unbound") unbound++; else bound++}
                END {printf "Selected buses enumerate %d entries, with %d bound and %d without a driver link.\n",n,bound,unbound}' "$OUT/hardware/device-bindings.tsv"
        fi
        if [ -n "$hardware_limits" ]; then printf '\n%s\n' "$hardware_limits"; fi
    fi
    printf '\n## Package management and vendor software\n\n'
    awk -F '\t' '$1~/^software\/(dpkg|opkg|rpm|apk|pacman)\.txt$/ && $2~/^(insufficient_permissions|partial|command_failure)$/ {
        printf "    %s  %s\n",$1,$2
    }' "$MANIFEST"
    if [ -r "$OUT/software/package-state.tsv" ]; then
        awk -F '\t' 'NR>1 {printf "    %-27s %s\n",$1,$2}' "$OUT/software/package-state.tsv"
    elif [ -z "$PACKAGE_MANAGERS" ]; then
        printf 'No package manager was detected. Executable and library listings are file-based observations.\n'
    fi
    if [ -r "$OUT/software/package-origins.tsv" ]; then
        printf '\nLocal APT version matches by origin category\n\n'
        awk -F '\t' 'NR>1 {count[$4]++} END {for(k in count) printf "    %-22s %d\n",k,count[k]}' "$OUT/software/package-origins.tsv"
        printf '\nCache matches suggest possible origins. Repository availability and installation provenance are unverified.\n'
    fi
    if [ -s "$OUT/software/vendor-files.txt" ]; then
        printf '\nVendor package files associated with service and system integration\n\n'
        awk '/^\[/ {pkg=$0} /\/(systemd\/system|init\.d|initramfs-tools|udev\/rules\.d|kernel\/install\.d)\// && !seen[pkg]++ {print "    " pkg}' "$OUT/software/vendor-files.txt"
    fi
    if [ "$MODE" = full ] && [ "$INIT_NAME" = systemd ]; then
        printf '\n## Failed services\n\n'
        if [ -s "$OUT/services/failed.txt" ]; then
            awk 'NR<=30 {print "    " $0}' "$OUT/services/failed.txt"
        elif awk -F '\t' '$1=="services/failed.txt" && ($2=="empty" || $2=="ok") {yes=1} END {exit !yes}' "$MANIFEST"; then
            printf 'No failed services were found. [Service query](services/failed.txt)\n'
        else
            printf 'Failed service evidence is unavailable. See the evidence manifest.\n'
        fi
    fi
    security=$(
        for item in lsm lockdown aslr selinux selinux-enforce seccomp-actions efi-secure-boot; do
            if [ -s "$OUT/security/$item.txt" ]; then
                printf '    %s %s\n' "$item" "$(summary_value "security/$item.txt")"
            elif [ -s "$OUT/security/$item.tsv" ]; then
                awk '{print "    " $0}' "$OUT/security/$item.tsv"
            fi
        done
    )
    if [ -n "$security" ]; then printf '\n## Security mechanisms\n\n%s\n' "$security"; fi
    if [ -r "$OUT/system/clock-assessment.tsv" ]; then
        printf '\n## Clock reliability\n\n'
        awk -F '\t' 'NR>1 {printf "    %-24s %s\n",$1,$2}' "$OUT/system/clock-assessment.tsv"
        printf '\n[Clock evidence](system/clock-assessment.tsv)\n'
    fi
    if [ "$BUILD_HOST" -eq 1 ]; then
        report_build_host
    fi
    findings_heading=0
    for table in storage/filesystem-capacity.tsv software/package-state.tsv updates/rauc-slots.tsv system/clock-assessment.tsv; do
        [ -r "$OUT/$table" ] || continue
        findings=$(case "$table" in
            storage/*) awk -F '\t' '
                NR>1 && $14!="-" {
                    if($13=="read_only") context="Limited spare capacity in the mounted image."
                    else if($13=="writable") context="Low free space can cause writes, updates or service operations to fail."
                    else context="Operational impact depends on the mount access state."
                    printf "    [%s] %s (%s, %s) is %s%% used with %s bytes available. %s\n",$14,$1,$3,$13,$7,$6,context
                }
                NR>1 && $15!="-" {
                    printf "    [%s] %s (%s, %s) reports %s bytes in a %s-byte partition (%s%% gap). %s\n",$15,$1,$3,$13,$4,$10,$11,$16
                }' "$OUT/$table" ;;
            software/*) awk -F '\t' '$1~/^(unpacked|half_configured|pending_triggers|other_abnormal)$/ && $2>0 {
                severity=($1~/^(half_configured|other_abnormal)$/?"warning":"advisory")
                print "    [" severity "] Packages " $1 ": " $2}' "$OUT/$table" ;;
            updates/*) awk -F '\t' '$10=="bad" {print "    [warning] " $1 ": RAUC marked this slot bad"}' "$OUT/$table" ;;
            system/*) awk -F '\t' '$1=="clock_warning" {print "    [warning] " $2}' "$OUT/$table" ;;
        esac)
        [ -n "$findings" ] || continue
        if [ "$findings_heading" -eq 0 ]; then
            printf '\n## Important findings\n\n'
            findings_heading=1
        fi
        printf '%s\n\n[Evidence](%s)\n\n' "$findings" "$table"
    done
    printf '\n## Collection limitations\n\n'
    awk -F '\t' 'NR>1 {count[$2]++} END {for (s in count) printf "- %s: %d\n",s,count[s]}' "$MANIFEST"
    if [ "$HAVE_TIMEOUT" -eq 0 ]; then printf '\nPer-command time limits are unavailable on this system.\n'; fi
    printf '\n## Evidence\n\n'
    printf '| Evidence path | Status |\n|---|---|\n'
    awk -F '\t' 'NR>1 {
        if ($3=="-") printf "| %s | %s |\n",$1,$2
        else printf "| [%s](%s) | %s |\n",$1,$1,$2
    }' "$MANIFEST"
    printf '\nThe machine-readable manifest includes evidence sources, duration, exit status and stderr paths. Failed or timed-out output can be partial.\n'
} > "$OUT/summary.md" || die "could not generate Markdown"
printf '%s\n' "Collection finished: $(date -u '+%Y%m%dT%H%M%SZ')" >> "$OUT/collection.log"
printf '\nInventory: %s\n' "$OUT"
if [ "$ARCHIVE" -eq 1 ]; then
    base=${OUT##*/}
    # No pipeline: both tar and gzip failures must be observable.
    if ! (
        set -C
        # A failed redirection must not remove an existing archive.
        {
            if ! chmod 600 "$OUT.tar.gz" || ! tar -czf - -C "$OUTPUT" "$base"; then
                rm -f "$OUT.tar.gz"
                exit 1
            fi
        } > "$OUT.tar.gz"
    ); then
        die 'archive creation failed; original inventory retained'
    fi
    printf 'Archive:   %s.tar.gz\n' "$OUT"
fi
