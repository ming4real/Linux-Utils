#!/bin/sh
# Read-only Linux storage audit. The report pipeline uses no scratch files.

VERSION=0.2.1
umask 077
LC_ALL=C
export LC_ALL
MODE=quick FORMAT=text OUTPUT='' ALL=0 BUILD_HOST=0 REDACT=0 VERBOSE=0
SELECTED='' PROJECTS='' BUILDS=''
NL='
'
TAB=$(printf '\t')

usage() {
    cat <<'HELP'
Usage: linux-storage-audit.sh [OPTIONS]

  --quick             Bounded survey of local filesystem views (default)
  --deep              Inspect more entries and descend further
  --mount PATH        Select an exact mount point (repeatable)
  --all-filesystems   Also survey local volatile and loop-backed views
  --build-host        Inspect identifiable Yocto build and cache locations
  --project-dir PATH  Inspect existing builds directly in this project (repeatable)
  --build-dir PATH    Inspect static configuration for an existing build (repeatable)
  --format text|json  Select the report format (default: text)
  --output PATH       Write a new report file or use - for stdout
                      Default: ./results/storage-audit-DATE.HOSTNAME.{txt,json}
  --verbose           Include successful probe statuses in text reports
  --redact            Mask identifiers and skip implicit home-directory scans
  --version           Show the utility version
  -h, --help          Show this help

Use --output - for a report without local output or temporary files.
HELP
}

die() { printf '%s\n' "linux-storage-audit: $*" >&2; exit 1; }
have() { command -v "$1" >/dev/null 2>&1; }

# Percent-encode delimiters and non-ASCII bytes. Keep path separators visible
# so the same representation can be used for mount and directory boundaries.
# This is literal AWK source, including its quote and backslash characters.
# shellcheck disable=SC2089
ENCODING='
    function encode(s,    i,c,out) {
        out=""
        for(i=1;i<=length(s);i++) {
            c=substr(s,i,1)
            if(c=="%") out=out "%25"
            else if(c~/[ -~]/) out=out c
            else out=out escapes[c]
        }
        return out
    }
    function init_encoding(    i) {
        for(i=1;i<256;i++) escapes[sprintf("%c",i)]=sprintf("%%%02X",i)
    }
'
encode_field() {
    case "$1" in
        *[![:print:]%]*) AUDIT_FIELD=$1 awk "$ENCODING"'BEGIN {init_encoding(); print encode(ENVIRON["AUDIT_FIELD"])}' ;;
        *) printf '%s\n' "$1" ;;
    esac
}
decode_path() {
    case "$1" in
        *%*|*\\*)
            encoded=$(AUDIT_FIELD=$1 awk '
                BEGIN {
                    p=ENVIRON["AUDIT_FIELD"]; hex="0123456789ABCDEF"
                    for(i=1;i<=length(p);i++) {
                        c=substr(p,i,1)
                        if(c=="%") {
                            a=index(hex,substr(p,i+1,1)); b=index(hex,substr(p,i+2,1))
                            if(a && b) {printf "\\0%03o",(a-1)*16+b-1; i+=2; continue}
                        }
                        if(c=="\\") printf "\\\\"
                        else printf "%s",c
                    }
                }')
            raw=$(printf '%b.' "$encoded"); raw=${raw%.} ;;
        *) raw=$1 ;;
    esac
}

# Lexical normalisation lets us check the mount table before filesystem I/O.
normalise_path() {
    case "$1" in /*) path=$1 ;; *) path=$PWD/$1 ;; esac
    AUDIT_FIELD=$path awk "$ENCODING"'
        BEGIN {
            init_encoding()
            count=split(ENVIRON["AUDIT_FIELD"],parts,"/")
            for(i=1;i<=count;i++) {
                if(parts[i]=="." || parts[i]=="") continue
                if(parts[i]=="..") {if(n) n--; continue}
                stack[++n]=parts[i]
            }
            if(!n) print "/"
            else {for(i=1;i<=n;i++) printf "/%s",encode(stack[i]); print ""}
        }'
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        -h|--help) usage; exit 0 ;;
        --version) printf '%s\n' "$VERSION"; exit 0 ;;
        --quick) MODE=quick ;;
        --deep) MODE=deep ;;
        --all-filesystems) ALL=1 ;;
        --build-host) BUILD_HOST=1 ;;
        --verbose) VERBOSE=1 ;;
        --redact) REDACT=1 ;;
        --mount|--project-dir|--build-dir|--format|--output)
            [ -n "${2-}" ] || die "$1 requires an argument"
            case "$1" in
                --format)
                    case "$2" in text|json) FORMAT=$2 ;; *) die 'format must be text or json' ;; esac ;;
                --output) OUTPUT=$2 ;;
                --mount|--project-dir|--build-dir)
                    have awk || die 'awk is required'
                    absolute=$(normalise_path "$2") || die "cannot resolve $1"
                    case "$1" in
                        --mount) SELECTED=$SELECTED$absolute$NL ;;
                        --project-dir) PROJECTS=$PROJECTS$absolute$NL; BUILD_HOST=1 ;;
                        --build-dir) BUILDS=$BUILDS$absolute$NL; BUILD_HOST=1 ;;
                    esac ;;
            esac
            shift ;;
        *) die "unknown argument: $1" ;;
    esac
    shift
done
if [ "$ALL" = 1 ] && [ -n "$SELECTED" ]; then die '--mount and --all-filesystems are mutually exclusive'; fi
have awk || die 'awk is required'
STAMP=$(date -u '+%Y%m%dT%H%M%SZ') || die 'cannot read the UTC clock'
if [ "$REDACT" = 1 ]; then host=anonymous
else host=$(uname -n 2>/dev/null) || host=unknown-host
fi
kernel=$(uname -r 2>/dev/null) || kernel=unknown
uid=$(id -u 2>/dev/null) || uid=unknown

# Linux mountinfo uses octal escapes even for tabs/newlines in mount paths.
MOUNTS=$(awk "$ENCODING"'
    function unescape(p,    i,a,b,c,r) {
        for(i=1;i<=length(p);i++) {
            a=substr(p,i,1); b=substr(p,i+1,3)
            if(a=="\\" && b~/^[0-7][0-7][0-7]$/) {
                c=substr(b,1,1)*64+substr(b,2,1)*8+substr(b,3,1)
                r=r sprintf("%c",c); i+=3
            } else r=r a
        }
        return r
    }
    function option(s,key,    n,i,p) {
        n=split(s,p,",")
        for(i=1;i<=n;i++) if(index(p[i],key "=")==1) return substr(p[i],length(key)+2)
        return ""
    }
    BEGIN {OFS="\t"; init_encoding()}
    {
        for(i=7;i<=NF && $i!="-";i++) {}
        if(i+3>NF || $1!~/^[0-9]+$/ || $3!~/^[0-9]+:[0-9]+$/ || $5!~/^\//) next
        fs=$(i+1); source=$(i+2); super=$(i+3); upper="-"
        if(fs~/^(tmpfs|devtmpfs|ramfs|hugetlbfs)$/ || source~/^\/dev\/(ram|zram)[0-9]+$/) kind="volatile"
        else if(fs=="overlay") {
            kind="overlay"; upper=option(super,"upperdir"); if(upper=="") upper="-"
            if($5~/\/merged$/ || $5~/\/io\.containerd\.runtime[^\/]*\/.*\/rootfs$/ ||
                ($5!="/" && upper~/\/io\.containerd\.snapshotter[^\/]*\/snapshots\//)) kind="container_overlay"
        }
        else if(source~/^\/dev\/loop[0-9]+$/) kind="loop"
        else if(fs~/^(ext[234]|xfs|btrfs|f2fs|bcachefs|vfat|msdos|exfat|ntfs3?|squashfs|erofs|ubifs|jffs2|zfs|iso9660|udf|nilfs2|reiserfs)$/) kind="local"
        else kind="excluded"
        access=($6~/(^|,)ro(,|$)/ || super~/(^|,)ro(,|$)/)?"read_only":"writable"
        options=$6 "," super
        gsub(/(^|,)(username|password|credentials|secret|token|key)=[^,]*/,"",options)
        path=encode(unescape($5))
        if(!(path in rows)) keys[++n]=path
        rows[path]=$1 OFS $3 OFS path OFS encode(unescape($4)) OFS fs OFS encode(unescape(source)) OFS access OFS kind OFS encode(unescape(options)) OFS encode(unescape(upper))
    }
    END {for(i=1;i<=n;i++) print rows[keys[i]]}
' /proc/self/mountinfo 2>/dev/null) || MOUNTS=

PLAN=$(printf '%s\n' "$MOUNTS" | AUDIT_SELECTED=$SELECTED awk -F '\t' -v all="$ALL" '
    BEGIN {
        OFS=FS
        n=split(ENVIRON["AUDIT_SELECTED"],a,"\n")
        for(i=1;i<=n;i++) if(a[i]!="") wanted[a[i]]=1
        explicit=(length(ENVIRON["AUDIT_SELECTED"])>0)
    }
    NF==10 {
        rows[++count]=$0; path[count]=$3; kind[count]=$8; device[count]=$2; fs[count]=$5
        mount_root[count]=$4; writable[count]=($7=="writable"); upper[count]=$10
        seen[$3]=1
        if($8=="excluded") blocked[$3]=1
    }
    END {
        missing=0
        for(p in wanted) if(!(p in seen)) missing=1
        if(missing) exit 2
        for(i=1;i<=count;i++) {
            # A local mount beneath an excluded view can still require
            # traversing that view to reach it.
            parent=path[i]
            while(sub(/\/[^\/]+$/,"",parent)) if(parent in blocked) {kind[i]="excluded"; break}
            if(kind[i]~/^(excluded|container_overlay)$/ || (explicit && !(path[i] in wanted))) continue
            key=device[i] SUBSEP fs[i]
            # Prefer the widest view of a device and then its writable mount.
            rank=(mount_root[i]=="/"?0:10000)+(writable[i]?0:5000)+length(path[i])
            if(!(key in best) || rank<priority[key]) {best[key]=i; priority[key]=rank}
            eligible[i]=key
        }
        for(i=1;i<=count;i++) {
            if(kind[i]=="excluded") {
                if(path[i] in wanted) print rows[i],"unsupported"
                continue
            }
            if(kind[i]=="container_overlay") {
                backing=""; best_length=0
                for(j=1;j<=count;j++) {
                    if(i==j || upper[i]=="-") continue
                    prefix=(path[j]=="/"?"/":path[j] "/")
                    if((upper[i]==path[j] || index(upper[i],prefix)==1) && length(path[j])>best_length) {
                        backing=path[j]; best_length=length(backing)
                    }
                }
                if(!explicit || path[i] in wanted || backing in wanted) print rows[i],"backing_only"
                continue
            }
            if(explicit && !(path[i] in wanted)) continue
            if(best[eligible[i]]!=i) state="duplicate_view"
            else if(!explicit && !all && kind[i]~/^(volatile|loop)$/) state="capacity_only"
            else state="selected"
            print rows[i],state
        }
    }') || die 'each --mount argument must name an exact mounted path in /proc/self/mountinfo'

HAVE_TIMEOUT=0
if have timeout; then
    if timeout -k 2 1 sh -c ':' >/dev/null 2>&1; then HAVE_TIMEOUT=2
    elif timeout 1 sh -c ':' >/dev/null 2>&1; then HAVE_TIMEOUT=1
    fi
fi
timed() {
    seconds=$1; shift
    case "$HAVE_TIMEOUT" in
        2) timeout -k 2 "$seconds" "$@" ;;
        1) timeout "$seconds" "$@" ;;
        *) "$@" ;;
    esac
}

elapsed_clock() {
    if IFS=' ' read -r elapsed rest 2>/dev/null < /proc/uptime; then
        case "$elapsed" in [0-9]*) printf '%s\n' "${elapsed%%.*}"; return ;; esac
    fi
    date +%s
}

# Keep command output on fd 3 and reduce diagnostics to status/counts. Raw
# diagnostics may contain private paths or manager configuration.
probe() (
    label=$1; shift
    result=$(
        { "$@" >&3; printf '\n@audit-exit\t%s\n' "$?"; } 2>&1 |
            awk -F '\t' '
                $1=="@audit-exit" && $2~/^[0-9]+$/ {rc=$2; next}
                NF && $0~/[^[:space:]]/ {
                    n++
                    if(tolower($0)~/permission denied|operation not permitted|access denied/) denied=1
                }
                END {
                    if(rc==124) status="timeout"
                    else if(rc==137) status="killed"
                    else if(rc==130 || rc==143) status="interrupted"
                    else if(rc!=0 && denied) status="insufficient_permissions"
                    else if(rc==127) status="missing_command"
                    else if(rc==78) status="unavailable"
                    else if(rc!=0) status="command_failure"
                    else status=(n?"warning":"ok")
                    printf "%s\t%s\t%d",status,(rc==""?"-":rc),n
                }'
    )
    printf 'P\t%s\t%s\n' "$label" "$result"
) 3>&1

# Longest visible mount prefix, with encoded path delimiters retained.
mount_for() (
    mount_row=
    best=0
    while IFS="$TAB" read -r rid dev point root fs source access kind options upper; do
        [ -n "$rid" ] || continue
        case "$1" in
            "$point"|"$point"/*) ;;
            /*) [ "$point" = / ] || continue ;;
            *) continue ;;
        esac
        if [ "${#point}" -gt "$best" ]; then
            best=${#point}
            mount_row=$rid$TAB$dev$TAB$point$TAB$root$TAB$fs$TAB$source$TAB$access$TAB$kind
        fi
    done <<EOF_MOUNTS
$MOUNTS
EOF_MOUNTS
    printf '%s\n' "$mount_row"
)

# Reject aliases reached through symlinks before issuing any recursive probe.
# mountinfo names the mount path itself, so only check components beneath it.
physical_directory() (
    decode_path "$1"; absolute=$raw
    decode_path "$2"; base=$raw
    rel=${absolute#"$base"}; rel=${rel#/}
    IFS=/
    set -f
    for part in $rel; do
        base=${base%/}/$part
        [ ! -L "$base" ] || exit 1
        [ -d "$base" ] || exit 2
        [ -x "$base" ] || exit 3
    done
    [ -d "$absolute" ] || exit 2
    [ -r "$absolute" ] && [ -x "$absolute" ] || exit 3
)

CAPABILITY=none
if have find && have sed && find /dev/null -maxdepth 0 -xdev -type f -print >/dev/null 2>&1; then
    if find /dev/null -maxdepth 0 -printf '' >/dev/null 2>&1 &&
        printf 'a\000b\000' | awk 'BEGIN{RS=sprintf("%c",0)} END{exit NR!=2}'; then
        CAPABILITY=gnu
    elif have stat && stat -c '%d %i %h %b %B %s %f' /dev/null >/dev/null 2>&1 &&
        find /dev/null -maxdepth 0 -exec sh -c ':' sh {} + >/dev/null 2>&1; then
        CAPABILITY=stat
    fi
fi

# Require byte units, NUL paths, a time limit and literal mount pruning.
# Stock BusyBox du provides -x and -d but cannot prune same-device binds.
ACCOUNTING=find_fallback
DU_CAPABILITY=missing
if have du; then
    DU_CAPABILITY=insufficient_options
    du_sample=$({ du -x -B1 -0 -d 0 -- /dev/null 2>/dev/null; printf '\n!%s\n' "$?"; } | tr '\000' '\n')
    excluded=$({ du -x -B1 -0 -d 0 --exclude=/dev/null -- /dev/null 2>/dev/null; printf '!%s\n' "$?"; } | tr '\000' '\n')
    if printf '%s\n' "$du_sample" | awk -F '\t' '
        NF==2 && $1~/^[0-9]+$/ && $2=="/dev/null" {ok=1}
        $0=="!0" {success=1} END{exit !(ok && success)}' &&
        [ "$excluded" = '!0' ]; then
        DU_CAPABILITY=prune_and_nul
        if [ "$HAVE_TIMEOUT" = 0 ]; then DU_CAPABILITY=missing_timeout
        elif ! printf 'a\000b\000' | awk 'BEGIN{RS=sprintf("%c",0)} END{exit NR!=2}'; then
            DU_CAPABILITY=awk_without_nul
        else ACCOUNTING=native_du
        fi
    fi
fi

if [ "$MODE" = quick ]; then
    DISCOVERY_DEPTH=6 FILE_LIMIT=12000 SCAN_SECONDS=8 FD_LIMIT=1024 SCAN_LIMIT=48 WALK_BUDGET=45
else
    DISCOVERY_DEPTH=6 FILE_LIMIT=90000 SCAN_SECONDS=35 FD_LIMIT=8192 SCAN_LIMIT=64 WALK_BUDGET=150
fi

# The fallback batches stat to avoid a process per file. A failed stat batch
# is retried individually so vanishing files cannot shift path/size pairs.
STAT_WORKER='
    tab=$(printf "\t")
    nl=$(printf "\n."); nl=${nl%.}
    set -f
    format="%d %i %h %b %B %s %f"
    print_row() {
        case "$2" in
            *[![:print:]%]*) path=$(AUDIT_FIELD=$2 awk "$ENCODING"'"'"'BEGIN {init_encoding(); print encode(ENVIRON["AUDIT_FIELD"])}'"'"') ;;
            *) path=$2 ;;
        esac
        printf "%s%s%s\n" "$1" "$tab" "$path"
    }
    if rows=$(stat -c "$format" "$@"); then
        IFS=$nl
        for row in $rows; do print_row "$row" "$1"; shift; done
    else
        for path do
            if row=$(stat -c "$format" "$path"); then print_row "$row" "$path"; fi
        done
    fi
'

# Pick nonoverlapping quick operands so one du invocation owns hard links
# across the measured subtrees.
native_operands() {
    printf '%s\n' "$SCAN_ROOTS" | awk -F '\t' -v mid="$1" '
        $1==mid && $3=="accounting" {paths[++n]=$2}
        END {
            for(i=1;i<=n;i++) {
                nested=0
                for(j=1;j<=n;j++)
                    if(i!=j && index(paths[i],paths[j]=="/"?"/":paths[j] "/")==1) {nested=1; break}
                if(!nested) print paths[i]
            }
        }'
}

native_walk() (
    mid=$1; point=$2; operands=$3; duration=$4
    depth=$(printf '%s\n' "$SCAN_ROOTS" | AUDIT_POINT=$point awk -F '\t' -v mid="$mid" '
        BEGIN {depth=2; point=ENVIRON["AUDIT_POINT"]}
        $1==mid {
            rest=substr($2,length(point)+1); sub(/^\//,"",rest)
            n=split(rest,parts,"/"); if(n>depth) depth=n
        }
        END {print depth+1}')
    set -- -x -B1 -0 -d "$depth" --exclude=.ssh --exclude=.gnupg \
        --exclude=credstore --exclude=credstore.encrypted
    if [ "$REDACT" = 1 ] && [ "$point" = / ]; then
        set -- "$@" --exclude=/home --exclude=/root
    fi
    count=0
    while IFS="$TAB" read -r _ _ boundary _; do
        [ -n "$boundary" ] || continue
        [ "$boundary" != "$point" ] || continue
        case "$boundary" in "${point%/}"/*) ;; *) continue ;; esac
        decode_path "$boundary"
        pattern=$(printf '%s.' "$raw" | sed 's/[][?*\\]/\\&/g'); pattern=${pattern%.}
        set -- "$@" "--exclude=$pattern"
        count=$((count + 1))
        if [ "$count" -gt 512 ]; then
            printf 'NS\t%s\tboundary_limit\t-\n' "$mid"
            exit 0
        fi
    done <<EOF_NATIVE_BOUNDARIES
$MOUNTS
EOF_NATIVE_BOUNDARIES
    set -- "$@" --
    while IFS= read -r path; do
        [ -n "$path" ] || continue
        printf 'NR\t%s\t%s\n' "$mid" "$path"
        decode_path "$path"
        set -- "$@" "$raw"
    done <<EOF_NATIVE_OPERANDS
$operands
EOF_NATIVE_OPERANDS
    {
        timed "$duration" du "$@"
        printf '!%s\0' "$?"
    } | AUDIT_SCOPES=$SCAN_ROOTS AUDIT_OPERANDS=$operands AUDIT_POINT=$point awk -v mid="$mid" -v redact="$REDACT" "$ENCODING"'
        BEGIN {
            RS=sprintf("%c",0); OFS="\t"; init_encoding(); rc="-"; point=ENVIRON["AUDIT_POINT"]
            n=split(ENVIRON["AUDIT_SCOPES"],rows,"\n")
            for(i=1;i<=n;i++) {
                split(rows[i],fields,"\t")
                if(fields[1]==mid) tracked[fields[2]]=1
            }
            n=split(ENVIRON["AUDIT_OPERANDS"],roots,"\n")
            for(i=1;i<=n;i++) operand[roots[i]]=1
        }
        /^![0-9]+$/ {rc=substr($0,2); next}
        {
            tab=index($0,"\t")
            bytes=substr($0,1,tab-1)
            if(!tab || bytes!~/^[0-9]+$/) next
            path=substr($0,tab+1)
            if(path~/[^ -~]|%/) path=encode(path)
            above=path; sub(/\/[^/]*$/,"",above); if(above=="") above="/"
            if(path in operand || path in tracked || (above!=point && above in tracked && children[above]++<256))
                print "N",mid,path,bytes
            else if(above==point && path!=point) {
                for(i=1;i<=16;i++) if(top_path[i]=="" || bytes+0>top_bytes[i]+0) {
                    for(j=16;j>i;j--) {top_path[j]=top_path[j-1]; top_bytes[j]=top_bytes[j-1]}
                    top_path[i]=path; top_bytes[i]=bytes; break
                }
            }
            if(path in operand) {total+=bytes; seen[path]=1; measured=1}
            if(above==point && path!=point) {child_total+=bytes; child_measured=1}
        }
        END {
            for(i=1;i<=16 && top_path[i]!="";i++) print "N",mid,top_path[i],top_bytes[i]
            missing=0; for(path in operand) if(!(path in seen)) missing++
            if(measured) print "NT",mid,sprintf("%.0f",total)
            else if(point in operand && child_measured) print "NT",mid,sprintf("%.0f",child_total)
            status=(rc==124?"timeout":rc==137?"killed":rc=="-" || rc==130 || rc==143?"interrupted":rc!=0?"command_failure":missing?"missing_totals":redact && point=="/"?"redacted":"ok")
            print "NS",mid,status,rc
            if(rc~/^[0-9]+$/) exit rc
        }
    '
)

# Append literal find patterns for every descendant mount, including
# same-device bind mounts, and for separately scheduled scan roots.
scan_tree() (
    sid=$1; mount_id=$2; start=$3; depth=$4
    pass=$5
    decode_path "$start"; base=$raw
    set -- "$base" -xdev
    if [ "$depth" -gt 0 ]; then set -- "$@" -maxdepth "$depth"; fi
    set -- "$@" '(' -name .ssh -o -name .gnupg -o -name credstore -o -name credstore.encrypted
    if [ "$REDACT" = 1 ]; then
        for pattern in /home /root; do
            if [ "$start" = / ]; then set -- "$@" -o -path "$pattern"; fi
        done
    fi
    boundaries=0
    {
        printf '%s\n' "$MOUNTS" | awk -F '\t' '{print $3}'
        printf '%s\n' "$SCAN_ROOTS" | awk -F '\t' '{print $2}'
    } |
    {
        while IFS= read -r point; do
            [ -n "$point" ] && [ "$point" != "$start" ] || continue
            case "$point" in "${start%/}"/*) ;; *) continue ;; esac
            decode_path "$point"
            pattern=$(printf '%s.' "$raw" | sed 's/[][?*\\]/\\&/g'); pattern=${pattern%.}
            set -- "$@" -o -path "$pattern"
            boundaries=$((boundaries + 1))
            if [ "$boundaries" -gt 512 ]; then
                printf 'S\t%s\t%s\t%s\tboundary_limit\t0\t%s\n' "$sid" "$mount_id" "$start" "$pass"
                exit 0
            fi
        done
        set -- "$@" ')' -prune -o
        case "$CAPABILITY" in
            gnu)
                {
                    timed "$SCAN_SECONDS" find "$@" -printf '%D %i %n %b 512 %s %y\t%p\0'
                    printf '!%s\0' "$?"
                } ;;
            stat)
                {
                    # The child passes this source to awk as one quoted argument.
                    # shellcheck disable=SC2090
                    export ENCODING
                    timed "$SCAN_SECONDS" find "$@" -exec sh -c "$STAT_WORKER" sh '{}' +
                    printf '!%s\n' "$?"
                } ;;
        esac |
            AUDIT_START=$start awk -v mode="$CAPABILITY" -v limit="$FILE_LIMIT" -v depth="$depth" \
                -v scan="$sid" -v mount="$mount_id" -v pass="$pass" "$ENCODING"'
                BEGIN {OFS="\t"; init_encoding(); if(mode=="gnu") RS=sprintf("%c",0); result="failed"; start=ENVIRON["AUDIT_START"]}
                /^![0-9]+$/ {
                    rc=substr($0,2)+0
                    result=(rc==124?"timeout":rc==137?"killed":rc==130 || rc==143?"interrupted":rc?"failed":pass=="apt"?"complete":depth_hit?"depth_limited":depth>0?"sample":"complete")
                    next
                }
                {
                    if(pass!="apt" && (pass=="files" || depth>0) && count>=limit) {result="entry_limit"; exit}
                    i=index($0,"\t"); if(!i) next
                    split(substr($0,1,i-1),m," "); path=substr($0,i+1)
                    if(mode=="gnu") path=encode(path)
                    type=m[7]
                    if(type~/^8...$/) type="f"
                    if(type~/^4...$/) type="d"
                    if(type!="f" && type!="d") type="other"
                    for(i=1;i<=6;i++) if(m[i]!~/^[0-9]+$/) next
                    relative=substr(path,length(start)+1)
                    sub(/^\//,"",relative)
                    if(depth>0 && type=="d" && relative!="" && split(relative,parts,"/")>=depth) depth_hit=1
                    count++
                    print (pass=="apt"?"AF":"F"),mount,scan,type,m[1],m[2],m[3],sprintf("%.0f",m[4]*m[5]),m[6],path
                }
                END {
                    print "S",scan,mount,start,result,count,pass
                    if(rc!="") exit rc
                }
            '
    }
)

# A path must be in a known local view before any existence or access checks.
located_directory() {
    mount_row=$(mount_for "$1")
    [ -n "$mount_row" ] || return 4
    IFS="$TAB" read -r loc_id _ loc_point _ _ _ _ loc_kind <<EOF_LOCATION
$mount_row
EOF_LOCATION
    [ "$loc_kind" != excluded ] || return 4
    physical_directory "$1" "$loc_point"
}

build_components() (
    for component in work deploy sysroots-components log buildstats; do
        location=${1%/}/$component
        if located_directory "$location"; then
            printf 'B\t%s\t%s\t%s\t%s\t%s\n' "$component" "$location" "$2" "$4" "$3"
        fi
    done
)

build_directories() (
    dirs=$BUILDS
    active=$NL
    for comm in /proc/[0-9]*/comm; do
        [ -r "$comm" ] || continue
        IFS= read -r name < "$comm" || continue
        case "$name" in bitbake*) ;; *) continue ;; esac
        directory=${comm%/comm}
        cwd=$(readlink "$directory/cwd" 2>/dev/null) || continue
        active=$active$(encode_field "$cwd")$NL
    done
    IFS=$NL
    set -f
    for project in $PROJECTS $BUILDS; do
        if ! located_directory "$project"; then
            printf 'B\tproject\t%s\t-\tunavailable\t-\n' "$project"
            continue
        fi
        dirs=$dirs$project$NL
        decode_path "$project"; base=$raw
        candidates=0
        set +f
        for child in "$base"/* "$base"/build*/* "$base"/experiment*/* "$base"/validation*/*; do
            [ -d "$child" ] || continue
            candidates=$((candidates + 1))
            if [ "$candidates" -gt 160 ]; then
                printf 'P\tbuild_discovery:%s\tentry_limit\t-\t0\n' "$project"
                break
            fi
            child_encoded=$(encode_field "$child")
            located_directory "$child_encoded" || continue
            if [ -f "$child/conf/local.conf" ] && [ ! -L "$child/conf" ]; then
                dirs=$dirs$child_encoded$NL
            fi
        done
        set -f
    done
    processed=$NL
    for dir in $dirs; do
        case "$processed" in *"$NL$dir$NL"*) continue ;; esac
        processed=$processed$dir$NL
        if ! located_directory "$dir"; then
            printf 'B\tbuild\t%s\t-\tunavailable\t-\n' "$dir"
            continue
        fi
        decode_path "$dir"; base=$raw
        conf=${dir%/}/conf
        if ! located_directory "$conf"; then
            printf 'B\tbuild\t%s\t-\tconfiguration_unavailable\t-\n' "$dir"
            continue
        fi
        set --
        for filename in site.conf auto.conf local.conf; do
            file=$base/conf/$filename
            if [ -L "$file" ]; then
                printf 'B\tconfiguration\t%s/%s\t-\tsymlink_skipped\t-\n' "$conf" "$filename"
            elif [ -f "$file" ]; then
                if [ -r "$file" ]; then set -- "$@" "$file"
                else printf 'B\tconfiguration\t%s/%s\t-\tinsufficient_permissions\t-\n' "$conf" "$filename"; fi
            fi
        done
        if [ "$#" -eq 0 ]; then
            printf 'B\tbuild\t%s\t-\tconfiguration_unavailable\t-\n' "$dir"
            continue
        fi
        owner=$(stat -c '%u' "$base" 2>/dev/null) || owner=-
        activity=unobserved
        for cwd in $active; do
            case "$cwd" in "$dir"|"${dir%/}"/*) activity=observed; break ;; esac
        done
        lock=absent
        if [ -e "$base/bitbake.lock" ]; then lock=present; fi
        printf 'V\t%s\t%s\t%s\t%s\n' "$dir" "$owner" "$activity" "$lock"
        printf 'B\tbuild\t%s\t%s\tinspection_only\t-\n' "$dir" "$conf"
        {
            BUILD_ROOT=$base timed 4 awk "$ENCODING"'
            function replace_literal(s,needle,value,    p) {
                p=index(s,needle)
                if(!p) return s
                return substr(s,1,p-1) value substr(s,p+length(needle))
            }
            function resolve(v,tmp) {
                v=replace_literal(v,"${TOPDIR}",top)
                if(tmp!="") v=replace_literal(v,"${TMPDIR}",tmp)
                if(v!~/^\// || v=="/" || v~/[$[:cntrl:]]/ || index(v,sprintf("%c",96))) return ""
                return v
            }
            BEGIN {OFS="\t"; top=ENVIRON["BUILD_ROOT"]; init_encoding()}
            /^[[:space:]]*(include|require|include_all)[[:space:]]/ {includes=1}
            /^[[:space:]]*(TMPDIR|DL_DIR|SSTATE_DIR|DEPLOY_DIR|DEPLOY_DIR_IMAGE|BUILDHISTORY_DIR)[[:space:]]*([?:]?=|[?][?]=)/ {
                key=$0; sub(/^[[:space:]]*/,"",key); sub(/[^A-Z_].*$/,"",key)
                value=$0; sub(/^[^=]*=[[:space:]]*/,"",value)
                sub(/[[:space:]]+#.*$/,"",value); sub(/[[:space:]]+$/,"",value)
                if(value~/^".*"$/ || value~/^\047.*\047$/) value=substr(value,2,length(value)-2)
                if((key in values) && values[key]!=value) ambiguous[key]=1
                values[key]=value; source[key]=FILENAME
            }
            END {
                tmp=(!ambiguous["TMPDIR"]?resolve(values["TMPDIR"],""):"")
                for(key in source) {
                    resolved=(!ambiguous[key]?resolve(values[key],tmp):"")
                    print key,(resolved!=""?encode(resolved):"-"),encode(source[key]), \
                        (resolved!=""?"declared_path":ambiguous[key]?"ambiguous":"unresolved")
                }
                if(includes) print "includes","-","-","unevaluated"
            }
            ' "$@"
            printf '@config-exit\t%s\n' "$?"
        } |
        while IFS="$TAB" read -r key encoded source status; do
            if [ "$key" = @config-exit ]; then
                case "$encoded" in
                    0) ;;
                    124|137) printf 'P\tstatic_build_settings\ttimeout\t%s\t0\n' "$encoded" ;;
                    *) printf 'P\tstatic_build_settings\tcommand_failure\t%s\t0\n' "$encoded" ;;
                esac
                continue
            fi
            candidate=$encoded
            if [ "$status" = declared_path ]; then
                decode_path "$encoded"; candidate=$(normalise_path "$raw")
                if located_directory "$candidate"; then status=declared_path
                else
                    case "$?" in
                        1) status=symlink_skipped ;;
                        2) status=missing_directory ;;
                        3) status=insufficient_permissions ;;
                        *) status=outside_local_scope ;;
                    esac
                fi
            fi
            printf 'B\t%s\t%s\t%s\t%s\t%s\n' "$key" "$candidate" "$source" "$status" "$dir"
            if [ "$key" = TMPDIR ] && [ "$status" = declared_path ]; then
                build_components "$candidate" "$source" "$dir" observed_subdirectory
            fi
        done
        # Defaults are hints only when the corresponding directories exist.
        # They are not labelled as the active configuration.
        for child in tmp downloads sstate-cache buildhistory; do
            child_path=${dir%/}/$child
            if located_directory "$child_path"; then
                printf 'B\t%s\t%s\t%s\tconventional_directory\t%s\n' "$child" "$child_path" "$conf" "$dir"
                if [ "$child" = tmp ]; then build_components "$child_path" "$conf" "$dir" conventional_directory; fi
            fi
        done
    done
)

plan_root() {
    location=$1
    purpose=${2:-accounting}
    mount_row=$(mount_for "$location")
    [ -n "$mount_row" ] || return 4
    IFS="$TAB" read -r loc_id _ loc_point _ _ _ _ loc_kind <<EOF_ROOT
$mount_row
EOF_ROOT
    case "$SELECTED_IDS" in *"$NL$loc_id$NL"*) ;; *) return 4 ;; esac
    [ "$loc_kind" != excluded ] || return 4
    physical_directory "$location" "$loc_point" || return "$?"
    entry=$loc_id$TAB$location
    case "$SCAN_ROOTS" in *"$NL$entry$TAB"*) return 0 ;; esac
    if [ "$scheduled" -ge "$SCAN_LIMIT" ]; then return 5; fi
    SCAN_ROOTS=$SCAN_ROOTS$entry$TAB$purpose$NL
    scheduled=$((scheduled + 1))
}

filesystem_usage() {
    id=$1 point=$2
    decode_path "$point"; mount_path=$raw
    device=-
    if have stat; then
        device=$(timed 3 stat -c '%d' "$mount_path") || device=-
        data=$(timed 3 stat -f -c '%S %b %f %a %c %d' "$mount_path") || data=
        if [ -n "$data" ] && printf '%s\n' "$data" | awk -v id="$id" -v dev="$device" '
            BEGIN {OFS="\t"}
            NF==6 && $1~/^[0-9]+$/ && $2~/^[0-9]+$/ && $3~/^[0-9]+$/ && $4~/^[0-9]+$/ &&
                $5~/^[0-9]+$/ && $6~/^[0-9]+$/ && $1>0 && $2>=$3 && $3>=$4 && $5>=$6 {
                print "U",id,sprintf("%.0f",$1*$2),sprintf("%.0f",$1*($2-$3)),
                    sprintf("%.0f",$1*$4),sprintf("%.0f",$1*($3-$4)),
                    ($5>0?$5:"-"),($5>0?sprintf("%.0f",$5-$6):"-"),($5>0?$6:"-"),dev,"statfs"
                valid=1
            }
            END {exit !valid}'; then return 0; fi
    fi
    have df || return 127
    blocks=$(timed 3 df -kP "$mount_path") || return "$?"
    inodes=$(timed 3 df -iP "$mount_path") || inodes=
    AUDIT_BLOCKS=$blocks AUDIT_INODES=$inodes awk -v id="$id" -v dev="$device" '
        function numbers(s, result,    lines,n,i,fields,m,j) {
            n=split(s,lines,"\n")
            for(i=2;i<=n;i++) {
                m=split(lines[i],fields,/[[:space:]]+/)
                for(j=5;j<m;j++) if(fields[j]~/^[0-9]+%$/ && fields[j-3]~/^[0-9]+$/ &&
                    fields[j-2]~/^[0-9]+$/ && fields[j-1]~/^-?[0-9]+$/) {
                    result[1]=fields[j-3]; result[2]=fields[j-2]; result[3]=fields[j-1]; return 1
                }
            }
            return 0
        }
        BEGIN {
            OFS="\t"
            if(!numbers(ENVIRON["AUDIT_BLOCKS"],b)) exit 1
            if(!numbers(ENVIRON["AUDIT_INODES"],i)) i[1]=i[2]=i[3]="-"
            print "U",id,sprintf("%.0f",b[1]*1024),sprintf("%.0f",b[2]*1024),sprintf("%.0f",b[3]*1024),"-",i[1],i[2],i[3],dev,"df"
        }'
}

ext_reserve() (
    id=$1 expected=$2
    decode_path "$3"; source=$raw
    case "$source" in /dev/*) ;; *) return 78 ;; esac
    if have tune2fs; then tool=tune2fs
    elif [ -x /usr/sbin/tune2fs ]; then tool=/usr/sbin/tune2fs
    elif [ -x /sbin/tune2fs ]; then tool=/sbin/tune2fs
    else return 127; fi
    metadata=$(timed 3 stat -L -c '%t:%T %F' "$source") || return "$?"
    case "$metadata" in *' block special file') ;; *) return 78 ;; esac
    printf '%s\n' "${metadata%% *}" | awk -F ':' -v expected="$expected" '
        function hex(s,   i,j,n) {
            n=0
            for(i=1;i<=length(s);i++) {
                j=index("0123456789abcdef",tolower(substr(s,i,1)))
                if(!j) return -1
                n=n*16+j-1
            }
            return n
        }
        NF==2 {ok=(hex($1) ":" hex($2)==expected)}
        END {exit !ok}' || return 78
    {
        timed 4 "$tool" -l "$source"
        printf 'audit-exit %s\n' "$?"
    } | awk -v id="$id" '
        $1=="audit-exit" {rc=$2; next}
        /^Reserved block count:[[:space:]]*[0-9]+[[:space:]]*$/ {reserved=$NF; seen=1}
        /^Block count:[[:space:]]*[0-9]+[[:space:]]*$/ {blocks=$NF}
        /^Block size:[[:space:]]*[0-9]+[[:space:]]*$/ {size=$NF}
        END {
            if(rc!="0") exit (rc==""?1:rc)
            if(!seen || size<=0 || blocks<=0 || reserved>blocks) exit 1
            printf "E\t%s\t%.0f\t%.0f\n",id,reserved*size,blocks*size
        }'
)

apt_locations() (
    unset APT_CONFIG
    if ! have apt-config; then return 127; fi
    {
        timed 4 apt-config shell ARCHIVES Dir::Cache::archives/d LISTS Dir::State::lists/d
        printf 'audit-exit %s\n' "$?"
    } |
        awk "$ENCODING"'
            BEGIN {OFS="\t"; init_encoding()}
            $1=="audit-exit" {rc=$2; next}
            /^(ARCHIVES|LISTS)=\047\/[^\047]+\047$/ {
                i=index($0,"="); key=substr($0,1,i-1); value=substr($0,i+2,length($0)-i-2)
                if(value!~/[[:cntrl:]]/) print "J",key,encode(value)
            }
            END {exit (rc==""?1:rc)}'
)

release_identity() {
    release=/etc/os-release
    [ -r "$release" ] || release=/usr/lib/os-release
    if [ -r "$release" ]; then
        awk "$ENCODING"'
            BEGIN {OFS="\t"; init_encoding()}
            /^(ID|ID_LIKE|PRETTY_NAME|VERSION_ID|CPE_NAME)=/ {
                i=index($0,"="); key=substr($0,1,i-1); value=substr($0,i+1)
                sub(/^["\047]/,"",value); sub(/["\047]$/,"",value)
                if(key=="CPE_NAME") {
                    if(value~/^cpe:(\/o:|2[.]3:o:)(openembedded|yocto|yoctoproject):/) print "Y","openembedded","os-release CPE"
                } else {
                    print "O",key,encode(value)
                    if(key~/^(ID|ID_LIKE)$/ && (" " value " ")~/ (poky|openembedded|yocto|oe) /) print "Y","openembedded","os-release ID"
                }
            }' "$release"
    else
        printf 'P\tos-release\tmissing_or_inaccessible\t-\t0\n'
    fi
    for marker in /etc/yocto-version /etc/oe-release /etc/openembedded-release /etc/poky-release; do
        if [ -r "$marker" ]; then printf 'Y\topenembedded\t%s\n' "$marker"; fi
    done
}

debian_sizes() (
    have dpkg-query || return 127
    unset DPKG_ADMINDIR DPKG_ROOT
    {
        timed 6 dpkg-query -W '-f=${db:Status-Abbrev}\t${binary:Package}\t${Version}\t${Installed-Size}\n'
        printf 'audit-exit\t%s\n' "$?"
    } | awk -F '\t' -v kernel="$kernel" '
        BEGIN {OFS=FS; limit=20}
        $1=="audit-exit" {rc=$2; next}
        $1~/^.i/ && $2~/^[A-Za-z0-9.+:-]+$/ && $3~/^[A-Za-z0-9.~:+-]+$/ && $4~/^[0-9]+$/ {
            bytes=$4*1024
            if($2~/^linux-(image|modules|headers)-/) {
                release=$2; sub(/:[^:]+$/,"",release)
                sub(/^linux-(image(-unsigned)?|modules(-extra)?|headers)-/,"",release)
                kind=(release~/^[0-9]+[.][0-9]+/ || release==kernel?"versioned":"metapackage")
                state=(kind=="metapackage"?"preserve_tracking":release==kernel?"running_match":"fallback_review")
                print "K",$2,$3,sprintf("%.0f",bytes),state,(kind=="versioned"?release:"-"),kind
            }
            i=used+1
            if(i>limit) i=limit
            else used=i
            if(bytes<=sizes[i] && sizes[i]!="") next
            while(i>1 && bytes>sizes[i-1]) {sizes[i]=sizes[i-1]; names[i]=names[i-1]; versions[i]=versions[i-1]; i--}
            sizes[i]=bytes; names[i]=$2; versions[i]=$3
        }
        END {
            for(i=1;i<=used;i++) print "G",names[i],versions[i],sprintf("%.0f",sizes[i])
            exit (rc==""?1:rc)
        }'
)

debian_autoremove() (
    have apt-get || return 127
    unset APT_CONFIG
    {
        timed 8 apt-get --simulate --no-download \
            -o Debug::NoLocking=true -o Dir::Cache::pkgcache= -o Dir::Cache::srcpkgcache= \
            -o Dir::Log::Terminal=/dev/null -o Dir::Log::History=/dev/null autoremove
        printf 'audit-exit %s\n' "$?"
    } | awk -v kernel="$kernel" '
        $1=="audit-exit" {rc=$2; next}
        $1=="Remv" && $2~/^[A-Za-z0-9.+:-]+$/ {
            if(++n<=50) printf "A\t%s\t%s\n",$2,(index($2,"linux-image-" kernel)==1?"running_match":"review")
        }
        END {
            if(n>50) printf "P\tapt_simulation_output\tentry_limit\t-\t%d\n",n
            exit (rc==""?1:rc)
        }'
)

deleted_open() (
    have readlink && have stat || exit 127
    checked=0 processes=0 inaccessible=0 missed=0
    for directory in /proc/[0-9]*/fd; do
        [ -d "$directory" ] || continue
        processes=$((processes + 1))
        if [ "$processes" -gt "$FD_LIMIT" ]; then
            printf 'P\tdeleted_open_processes\tentry_limit\t-\t%d\n' "$FD_LIMIT"
            break
        fi
        if [ ! -r "$directory" ] || [ ! -x "$directory" ]; then
            inaccessible=$((inaccessible + 1))
            continue
        fi
        process=${directory#/proc/}; process=${process%/fd}
        for fd in "$directory"/[0-9]*; do
            [ -L "$fd" ] || continue
            checked=$((checked + 1))
            if [ "$checked" -gt "$FD_LIMIT" ]; then
                printf 'P\tdeleted_open_entries\tentry_limit\t-\t%d\n' "$FD_LIMIT"
                break 2
            fi
            target=$(readlink "$fd") || { missed=$((missed + 1)); continue; }
            case "$target" in
                /memfd:*|/SYSV*) continue ;;
                /*' (deleted)') ;;
                *) continue ;;
            esac
            target=${target% (deleted)}
            path=$(encode_field "$target")
            mount_row=$(mount_for "$path")
            [ -n "$mount_row" ] || continue
            IFS="$TAB" read -r mid _ _ _ _ _ _ kind <<EOF_OPEN
$mount_row
EOF_OPEN
            [ "$kind" != excluded ] || continue
            case "$SELECTED_IDS" in *"$NL$mid$NL"*) ;; *) continue ;; esac
            meta=$(stat -L -c '%d %i %h %b %B %s %f' "$fd") || continue
            printf '%s\t%s\t%s\t%s\n' "$mid" "$process" "$path" "$meta" |
                awk -F '\t' 'BEGIN {OFS=FS}
                    {
                        split($4,m," ")
                        if(m[3]!=0 || m[7]!~/^8...$/) next
                        print "D",$1,$2,$3,m[1],m[2],sprintf("%.0f",m[4]*m[5]),m[6]
                    }'
        done
    done
    if [ "$inaccessible" -gt 0 ]; then printf 'P\tdeleted_open_processes\tinsufficient_permissions\t-\t%d\n' "$inaccessible"; fi
    if [ "$missed" -gt 0 ]; then printf 'P\tdeleted_open_links\tunreadable_or_vanished\t-\t%d\n' "$missed"; fi
)

recovery_evidence() {
    if [ -r /etc/rauc/system.conf ]; then
        awk "$ENCODING"'
            BEGIN {OFS="\t"; init_encoding()}
            /^\[slot\.[A-Za-z0-9._-]+\]/ {slot=$0; sub(/^\[/,"",slot); sub(/\].*$/,"",slot); next}
            /^\[/ {slot=""}
            slot!="" && /^[[:space:]]*device[[:space:]]*=/ {
                p=$0; sub(/^[^=]*=[[:space:]]*/,"",p)
                if(p~/^\/dev\/[A-Za-z0-9._\/+-]+$/) print "L",slot,encode(p),"rauc_configuration"
            }
        ' /etc/rauc/system.conf
    fi
    for path in /sys/class/block/*; do
        [ -r "$path/partition" ] && [ -r "$path/dev" ] || continue
        IFS= read -r devnum < "$path/dev" || continue
        case "$devnum" in *[!0-9:]*) continue ;; esac
        file=/run/udev/data/b$devnum
        [ -r "$file" ] || continue
        awk -v device="/dev/${path##*/}" "$ENCODING"'
            BEGIN {OFS="\t"; init_encoding()}
            /^E:ID_PART_ENTRY_NAME=/ {
                label=substr($0,index($0,"=")+1)
                if(tolower(label)~/(^|[_.-])(recovery|rootfs|system|firmware|update|slot)([_.-]|$)/ ||
                   tolower(label)~/(rootfs|system|boot)[ab]$/)
                    print "L",encode(label),encode(device),"cached_partition_label"
            }
        ' "$file"
    done
}

# Only contact an existing local manager. Do not trigger socket activation
# when the daemon is not visible in this process namespace.
manager_running() (
    wanted=$1; seen=0
    for comm in /proc/[0-9]*/comm; do
        [ -r "$comm" ] || continue
        seen=$((seen + 1))
        [ "$seen" -le 4096 ] || return 1
        IFS= read -r name < "$comm" || continue
        [ "$name" != "$wanted" ] || return 0
    done
    return 1
)

# Only named fields are requested. Full container inspection would expose
# environment variables and application settings.
docker_storage() (
    unset DOCKER_CONTEXT DOCKER_HOST DOCKER_TLS_VERIFY DOCKER_CERT_PATH
    docker_inventory() {
        seconds=$1; shift
        # Docker expects a directory. This procfs directory cannot contain
        # a client config file and needs no scratch directory.
        timed "$seconds" docker --config /proc/self/fdinfo --host "unix://$DOCKER_SOCKET" "$@"
    }
    root=$(docker_inventory 4 info --format '{{.DockerRootDir}}') || return "$?"
    case "$root" in /*) ;; *) return 78 ;; esac
    path=$(normalise_path "$root")
    printf 'W\tdocker\t%s\n' "$path"
    mount_row=$(mount_for "$path")
    mid=${mount_row%%"$TAB"*}
    case "$SELECTED_IDS" in *"$NL$mid$NL"*) ;; *) return 0 ;; esac

    space_rows=
    if docker_inventory 3 system df --help 2>/dev/null | awk '/--format([[:space:]]|=)/ {found=1} END{exit !found}'; then
        space_rows=$(probe docker_space_format docker_inventory 10 system df --format '{{.Type}}{{"\t"}}{{.TotalCount}}{{"\t"}}{{.Active}}{{"\t"}}{{.Size}}{{"\t"}}{{.Reclaimable}}' |
            awk -F '\t' 'BEGIN {OFS=FS}
            $1=="P" {print; next}
            NF==5 && $1~/^(Images|Containers|Local Volumes|Build Cache)$/ &&
                $2~/^[0-9]+$/ && $3~/^[0-9]+$/ &&
                $4~/^[0-9.]+[A-Za-z]+$/ && $5~/^[0-9.]+[A-Za-z]+( \([0-9]+%\))?$/ {
                print "X",$1,$2,$3,$4,$5
            }')
    fi
    if printf '%s\n' "$space_rows" | awk -F '\t' '$1=="X" {rows=1}
        $1=="P" && $3~/^(ok|warning)$/ {success=1} END{exit !(rows && success)}'; then
        printf '%s\n' "$space_rows" | awk -F '\t' 'BEGIN {OFS=FS}
            $1=="P" {$2="docker_space"} {print}'
    else
        printf '%s\n' "$space_rows" | awk -F '\t' '$1=="P"'
        probe docker_space docker_inventory 10 system df | awk '
            BEGIN {OFS="\t"}
            /^P\t/ {print; next}
            {
                if($1=="Images" || $1=="Containers") {category=$1; i=2}
                else if(($1=="Local" && $2=="Volumes") || ($1=="Build" && $2=="Cache")) {
                    category=$1 " " $2; i=3
                } else next
                if($i~/^[0-9]+$/ && $(i+1)~/^[0-9]+$/ && $(i+2)~/^[0-9.]+[A-Za-z]+$/ &&
                    $(i+3)~/^[0-9.]+[A-Za-z]+$/)
                    print "X",category,$i,$(i+1),$(i+2),$(i+3) ($(i+4)~/^\([0-9]+%\)$/?" " $(i+4):"")
            }'
    fi
    probe docker_images docker_inventory 5 image ls --format '{{.Repository}}:{{.Tag}}{{"\t"}}{{.ID}}{{"\t"}}{{.Size}}' |
        awk -F '\t' '$1=="P" {print; next}
            NF==3 && $1~/^[A-Za-z0-9_<>.\/:+@-]+$/ && $2~/^[a-f0-9]+$/ && $3~/^[0-9.]+[A-Za-z]+$/ {
                if(++n<=50) printf "Ximage\t%s\t%s\t%s\n",$1,$2,$3
            }'
    probe docker_volumes docker_inventory 5 volume ls --format '{{.Name}}' |
        awk '$1=="P" {print; next} /^[A-Za-z0-9_.-]+$/ {if(++n<=50) print "Xvolume\t" $0}'
    ids=$(probe docker_container_list docker_inventory 5 container ls -aq |
        awk '/^P\t/ || (/^[0-9a-f]+$/ && ++count<=33)')
    printf '%s\n' "$ids" | awk '/^P\t/'
    set --
    IFS=$NL
    set -f
    for id in $ids; do
        case "$id" in ''|*[!0-9a-f]*) continue ;; esac
        [ "$#" -lt 32 ] || { printf 'P\tdocker_containers\tentry_limit\t-\t32\n'; break; }
        set -- "$@" "$id"
    done
    if [ "$#" -gt 0 ]; then
        template='{{.Name}}{{"\t"}}{{.Config.Image}}{{"\t"}}{{.State.Status}}{{"\t"}}{{printf "%q" .LogPath}}{{"\t"}}{{with index .GraphDriver.Data "UpperDir"}}{{printf "%q" .}}{{else}}""{{end}}{{"\t"}}{{.HostConfig.LogConfig.Type}}{{"\t"}}{{with index .HostConfig.LogConfig.Config "max-size"}}{{.}}{{else}}-{{end}}{{"\t"}}{{with index .HostConfig.LogConfig.Config "max-file"}}{{.}}{{else}}-{{end}}'
        probe docker_containers docker_inventory 6 container inspect --format "$template" "$@" |
            awk -F '\t' "$ENCODING"'
                function path(p) {
                    if(p !~ /^"\/[^"\\[:cntrl:]]*"$/) return "-"
                    return encode(substr(p,2,length(p)-2))
                }
                BEGIN {OFS=FS; init_encoding()}
                $1=="P" {print; next}
                NF==8 && $1~/^\/[A-Za-z0-9_.-]+$/ && $2~/^[A-Za-z0-9_.\/:@+-]+$/ && $3~/^[a-z]+$/ {
                    driver=($6~/^[A-Za-z0-9_.-]+$/?$6:"-")
                    maxsize=($7~/^[A-Za-z0-9.-]+$/?$7:"-")
                    maxfiles=($8~/^[0-9]+$/?$8:"-")
                    print "Xcontainer",substr($1,2),$2,$3,path($4),path($5),driver,maxsize,maxfiles
                }'
    fi
)

manager_socket() { [ -S "$1" ]; }

containerd_snapshot() (
    address=/run/containerd/containerd.sock
    names=$(timed 4 ctr --address "$address" namespaces list -q) || return "$?"
    IFS=$NL
    set -f
    count=0
    for namespace in $names; do
        case "$namespace" in ''|*[!A-Za-z0-9_.-]*) continue ;; esac
        printf 'Xnamespace\t%s\n' "$namespace"
        count=$((count + 1))
        if [ "$count" -gt 3 ]; then continue; fi
        if containers=$(timed 3 ctr --address "$address" --namespace "$namespace" containers list -q); then
            task_status=observed
            tasks=$(timed 3 ctr --address "$address" --namespace "$namespace" tasks list) || task_status=unknown
            AUDIT_CONTAINERS=$containers AUDIT_TASKS=$tasks awk -v namespace="$namespace" -v status="$task_status" '
                BEGIN {
                    OFS="\t"
                    n=split(ENVIRON["AUDIT_TASKS"],rows,"\n")
                    for(i=2;i<=n;i++) {split(rows[i],fields,/[[:space:]]+/); task[fields[1]]=fields[3]}
                    n=split(ENVIRON["AUDIT_CONTAINERS"],ids,"\n")
                    for(i=1;i<=n && i<=50;i++) if(ids[i]~/^[A-Za-z0-9_.-]+$/) {
                        state=(status=="unknown"?"unknown":ids[i] in task?tolower(task[ids[i]]):"no_task_observed")
                        if(state!~/^[a-z_]+$/) state="unknown"
                        print "Xctr",namespace,"container",ids[i],state
                    }
                }'
        else
            printf 'P\tcontainerd_containers\tcommand_failure\t-\t0\n'
        fi
        if images=$(timed 3 ctr --address "$address" --namespace "$namespace" images list -q); then
            printf '%s\n' "$images" | awk -v namespace="$namespace" '
                /^[A-Za-z0-9_.\/:@+-]+$/ && NR<=50 {printf "Xctr\t%s\timage\t%s\t-\n",namespace,$0}'
        else
            printf 'P\tcontainerd_images\tcommand_failure\t-\t0\n'
        fi
    done
    if [ "$count" -gt 3 ]; then printf 'P\tcontainerd_details\tentry_limit\t-\t%s\n' "$count"; fi
)

container_storage() {
    DOCKER_SOCKET=/run/docker.sock
    if ! manager_socket "$DOCKER_SOCKET" && manager_socket "/run/user/$uid/docker.sock"; then DOCKER_SOCKET=/run/user/$uid/docker.sock; fi
    docker_relevant=yes
    if [ -n "$SELECTED" ]; then
        docker_relevant=no
        docker_hint=/var/lib/docker
        docker_config=/etc/docker/daemon.json
        if [ "$DOCKER_SOCKET" != /run/docker.sock ] && [ -n "${HOME:-}" ]; then
            docker_hint=$HOME/.local/share/docker
            docker_config=$HOME/.config/docker/daemon.json
        fi
        if [ -r "$docker_config" ]; then
            value=$(awk 'match($0,/"data-root"[[:space:]]*:[[:space:]]*"\/[^"\\[:cntrl:]]*"/) {
                path=substr($0,RSTART,RLENGTH); sub(/^[^:]*:[[:space:]]*"/,"",path); sub(/"$/,"",path); print path; exit
            }' "$docker_config")
            if [ -n "$value" ]; then docker_hint=$value; fi
        fi
        mount_row=$(mount_for "$(normalise_path "$docker_hint")")
        mid=${mount_row%%"$TAB"*}
        case "$SELECTED_IDS" in *"$NL$mid$NL"*) docker_relevant=yes ;; esac
        while IFS="$TAB" read -r _ _ _ _ _ _ _ _ _ upper; do
            case "$upper" in
                */overlay2/*|*/fuse-overlayfs/*)
                    mount_row=$(mount_for "$upper")
                    mid=${mount_row%%"$TAB"*}
                    case "$SELECTED_IDS" in *"$NL$mid$NL"*) docker_relevant=yes; break ;; esac ;;
            esac
        done <<EOF_DOCKER_MOUNTS
$MOUNTS
EOF_DOCKER_MOUNTS
    fi
    if [ "$docker_relevant" = yes ] && manager_socket "$DOCKER_SOCKET"; then
        if ! have docker; then printf 'P\tdocker_manager\tmissing_command\t127\t0\n'
        elif ! manager_running dockerd; then printf 'P\tdocker_manager\tdaemon_not_visible\t-\t0\n'
        else probe docker_manager docker_storage; fi
    elif [ "$docker_relevant" = yes ] && [ -d /var/lib/docker ]; then
        printf 'P\tdocker_manager\tsocket_unavailable\t-\t0\n'
    fi

    container_root=/var/lib/containerd
    if [ -r /etc/containerd/config.toml ]; then
        value=$(awk '
            /^[[:space:]]*\[/ {section=1}
            !section && /^[[:space:]]*root[[:space:]]*=[[:space:]]*"\/[^"[:cntrl:]]+"/ {
                sub(/^[^"]*"/,""); sub(/".*$/,""); print; exit
            }' /etc/containerd/config.toml)
        if [ -n "$value" ]; then container_root=$value; fi
    fi
    container_root=$(normalise_path "$container_root")
    mount_row=$(mount_for "$container_root")
    mid=${mount_row%%"$TAB"*}
    case "$SELECTED_IDS" in *"$NL$mid$NL"*) ;; *) return 0 ;; esac
    if located_directory "$container_root"; then printf 'W\tcontainerd\t%s\n' "$container_root"; fi
    if manager_socket /run/containerd/containerd.sock; then
        if ! have ctr; then printf 'P\tcontainerd_manager\tmissing_command\t127\t0\n'
        elif ! manager_running containerd; then printf 'P\tcontainerd_manager\tdaemon_not_visible\t-\t0\n'
        else probe containerd_manager containerd_snapshot; fi
    fi
}

collect() {
    printf 'H\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$STAMP" "$(encode_field "$host")" "$(encode_field "$kernel")" \
        "$MODE" "$uid" "$REDACT" "$CAPABILITY"
    if [ -z "$MOUNTS" ]; then printf 'P\tmountinfo\tmissing_or_inaccessible\t-\t0\n'; fi
    if [ "$HAVE_TIMEOUT" = 0 ]; then printf 'P\tcommand_timeout\tmissing_capability\t-\t0\n'; fi
    if [ "$CAPABILITY" = none ]; then printf 'P\tfile_traversal\tmissing_capability\t-\t0\n'; fi
    os=$(release_identity)
    printf '%s\n' "$os"
    debian=no
    if printf '%s\n' "$os" | awk -F '\t' '$1=="O" && $2~/^(ID|ID_LIKE)$/ &&
        ((" " $3 " ")~/( |%20)(debian|ubuntu)( |%20)/ || $3~/^(debian|ubuntu)$/) {yes=1} END {exit !yes}'; then
        debian=yes
    fi

    SELECTED_IDS=$NL; measured_views=0
    while IFS="$TAB" read -r mid dev point root fs source access kind options upper state; do
        [ -n "$mid" ] || continue
        printf 'M\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
            "$mid" "$dev" "$point" "$root" "$fs" "$source" "$access" "$kind" "$options" "$upper" "$state"
        case "$state" in duplicate_view|unsupported|backing_only) continue ;; esac
        if [ "$state" = selected ]; then SELECTED_IDS=$SELECTED_IDS$mid$NL; fi
        measured_views=$((measured_views + 1))
        if [ "$measured_views" -gt 64 ]; then
            printf 'P\tcapacity:%s\tview_limit\t-\t0\n' "$mid"
            continue
        fi
        if [ "$VERBOSE" = 1 ]; then printf 'Measuring filesystem %s\n' "$mid" >&2; fi
        probe "capacity:$mid" filesystem_usage "$mid" "$point"
        case "$fs" in ext2|ext3|ext4) probe "ext_reserve:$mid" ext_reserve "$mid" "$dev" "$source" ;; esac
    done <<EOF_PLAN
$PLAN
EOF_PLAN
    if [ -z "$PLAN" ]; then printf 'P\tlocal_filesystems\tno_eligible_views\t-\t0\n'; fi

    SCAN_ROOTS=$NL; scheduled=0
    apt_archives=/var/cache/apt/archives; apt_lists=/var/lib/apt/lists; apt_config_probe=
    if [ "$debian" = yes ] && have apt-config; then
        apt_paths=$(probe apt_configuration apt_locations)
        while IFS="$TAB" read -r event key path code count; do
            case "$event:$key" in
                J:ARCHIVES) decode_path "$path"; apt_archives=$(normalise_path "$raw") ;;
                J:LISTS) decode_path "$path"; apt_lists=$(normalise_path "$raw") ;;
                P:*) apt_config_probe=$event$TAB$key$TAB$path$TAB$code$TAB$count ;;
            esac
        done <<EOF_APT
$apt_paths
EOF_APT
    fi
    if [ -n "$apt_config_probe" ]; then
        apt_scope=no
        for path in "$apt_archives" "$apt_lists"; do
            mount_row=$(mount_for "$path")
            mid=${mount_row%%"$TAB"*}
            case "$SELECTED_IDS" in *"$NL$mid$NL"*) apt_scope=yes ;; esac
        done
        if [ -z "$SELECTED" ] || [ "$apt_scope" = yes ]; then printf '%s\n' "$apt_config_probe"; fi
    fi
    printf 'J\tARCHIVES\t%s\nJ\tLISTS\t%s\n' "$apt_archives" "$apt_lists"
    CONTAINER_ROWS=$(container_storage)
    printf '%s\n' "$CONTAINER_ROWS"
    if [ "$CAPABILITY" != none ] || [ "$ACCOUNTING" = native_du ]; then
        # Track likely cleanup targets inside the native walk and schedule
        # disjoint fallback walks or bounded individual-file discovery.
        for path in "$apt_archives" "$apt_lists" /var/log /var/cache /var/tmp /tmp \
            /var/crash /var/lib/systemd/coredump /var/lib/docker /var/lib/containers/storage \
            /var/lib/containerd /var/lib/swupdate /var/lib/rauc /mnt/update /boot \
            /usr/lib/modules /lib/modules; do
            if plan_root "$path"; then :
            elif [ "$?" = 3 ]; then printf 'P\tcandidate_scope:%s\tinsufficient_permissions\t-\t0\n' "$path"; fi
        done
        while IFS="$TAB" read -r event _ point _ _ layer _; do
            case "$event" in
                W) ;;
                Xcontainer) point=$layer ;;
                *) continue ;;
            esac
            case "$point" in /) continue ;; /*) ;; *) continue ;; esac
            if plan_root "$point"; then :
            elif [ "$?" = 3 ]; then printf 'P\tcontainer_scope:%s\tinsufficient_permissions\t-\t0\n' "$point"; fi
        done <<EOF_CONTAINERS
$CONTAINER_ROWS
EOF_CONTAINERS
    fi
    if [ "$BUILD_HOST" = 1 ]; then
        BUILD_ROWS=$(probe build_configuration build_directories)
        printf '%s\n' "$BUILD_ROWS"
        while IFS="$TAB" read -r event kind point _ state _; do
            [ "$event" = B ] || continue
            case "$state" in inspection_only|declared_path|observed_subdirectory|conventional_directory) ;; *) continue ;; esac
            if [ "$CAPABILITY" = none ] && [ "$ACCOUNTING" != native_du ]; then continue; fi
            if plan_root "$point"; then :
            else
                case "$?" in 3) status=insufficient_permissions ;; 5) status=scan_limit ;; *) status=outside_selected_views ;; esac
                printf 'P\tbuild_scope:%s\t%s\t-\t0\n' "$point" "$status"
            fi
        done <<EOF_BUILDS
$BUILD_ROWS
EOF_BUILDS
    fi
    if [ "$CAPABILITY" != none ] || [ "$ACCOUNTING" = native_du ]; then
        while IFS="$TAB" read -r mid dev point root fs source access kind options upper state; do
            case "$kind" in overlay|container_overlay)
                if [ "$upper" != - ] && located_directory "$upper" && [ "$loc_id" != "$mid" ]; then
                    printf 'O\tupper_filesystem:%s\t%s\n' "$mid" "$loc_id"
                    if [ "$state" = selected ]; then plan_root "$upper" || :; fi
                fi ;;
            esac
            [ "$state" = selected ] || continue
            if [ "$MODE" = quick ]; then purpose=sample
            else purpose=accounting
            fi
            if plan_root "$point" "$purpose"; then :
            else
                case "$?" in 3) status=insufficient_permissions ;; 5) status=scan_limit ;; *) status=unavailable ;; esac
                printf 'P\tscan_root:%s\t%s\t-\t0\n' "$mid" "$status"
            fi
        done <<EOF_SCOPES
$PLAN
EOF_SCOPES
        printf '%s\n' "$SCAN_ROOTS" | awk -F '\t' 'NF==3 {print "T\t" $0}'
        broad_views=$(
            printf '%s\n' "$PLAN" | awk -F '\t' '$11=="selected" {n++} END {print n+0}'
        )
        if [ "$ACCOUNTING" = native_du ]; then
            native_deadline=$(($(elapsed_clock) + WALK_BUDGET))
            native_views=$broad_views
            while IFS="$TAB" read -r mid _ point _ _ _ _ _ _ _ state; do
                [ "$state" = selected ] || continue
                operands=
                if [ "$MODE" = quick ]; then operands=$(native_operands "$mid"); fi
                if [ -z "$operands" ]; then
                    if physical_directory "$point" "$point"; then operands=$point
                    else
                        case "$?" in 3) status=insufficient_permissions ;; *) status=unavailable ;; esac
                        printf 'NS\t%s\t%s\t-\n' "$mid" "$status"
                    fi
                fi
                remaining=$((native_deadline - $(elapsed_clock)))
                duration=$((remaining / native_views))
                native_views=$((native_views - 1))
                [ -n "$operands" ] || continue
                if [ "$remaining" -le 0 ]; then
                    printf 'NS\t%s\tbudget_exhausted\t-\n' "$mid"
                else
                    if [ "$duration" -lt 1 ]; then duration=1; fi
                    probe "accounting:$mid" native_walk "$mid" "$point" "$operands" "$duration"
                fi
            done <<EOF_NATIVE_PLAN
$PLAN
EOF_NATIVE_PLAN
            WALK_BUDGET=20
            SCAN_SECONDS=3
        fi
        scan=0
        deadline=$(elapsed_clock)
        deadline=$((deadline + WALK_BUDGET))
        while IFS="$TAB" read -r mid start purpose; do
            [ -n "$mid" ] || continue
            [ "$CAPABILITY" != none ] || continue
            scan=$((scan + 1))
            pass=accounting
            if [ "$ACCOUNTING" = native_du ]; then
                pass=files
                if [ "$start" = "$apt_archives" ] || [ "$start" = "$apt_lists" ]; then pass=apt; fi
            fi
            now=$(elapsed_clock)
            remaining=$((deadline - now))
            if [ "$remaining" -le 0 ]; then
                printf 'S\t%s\t%s\t%s\tbudget_exhausted\t0\t%s\n' "$scan" "$mid" "$start" "$pass"
                continue
            fi
            mount_row=$(mount_for "$start")
            IFS="$TAB" read -r mid dev point root fs source access kind <<EOF_START
$mount_row
EOF_START
            depth=0
            if [ "$purpose" = sample ] || [ "$HAVE_TIMEOUT" = 0 ]; then depth=$DISCOVERY_DEPTH; fi
            if [ "$pass" = apt ]; then depth=1; fi
            if [ "$VERBOSE" = 1 ]; then printf 'Scanning view %s, scope %s\n' "$mid" "$scan" >&2; fi
            duration=$SCAN_SECONDS
            if [ "$pass" = accounting ] && [ "$MODE" = deep ] && [ "$start" = "$point" ] && [ "$broad_views" -gt 0 ]; then
                duration=$((remaining / broad_views))
                broad_views=$((broad_views - 1))
                if [ "$duration" -lt 1 ]; then duration=1; fi
            fi
            if [ "$remaining" -lt "$duration" ]; then duration=$remaining; fi
            SCAN_SECONDS=$duration probe "scan:$scan" scan_tree "$scan" "$mid" "$start" "$depth" "$pass"
        done <<EOF_SCAN
$SCAN_ROOTS
EOF_SCAN
    fi

    mount_row=$(mount_for /var/lib/dpkg)
    package_mount=${mount_row%%"$TAB"*}
    if [ "$debian" = yes ] &&
        { [ -z "$SELECTED" ] || case "$SELECTED_IDS" in *"$NL$package_mount$NL"*) true ;; *) false ;; esac; }; then
        probe installed_packages debian_sizes
        probe apt_simulation debian_autoremove
    fi
    recovery_evidence
    probe deleted_open deleted_open
    end=$(date -u '+%Y%m%dT%H%M%SZ') || end=-
    printf 'Z\t%s\n' "$end"
}

render() {
    awk -F '\t' -v version="$VERSION" -v format="$FORMAT" -v verbose="$VERBOSE" \
        -v build_host="$BUILD_HOST" -v file_limit="$FILE_LIMIT" \
        -v accounting="$ACCOUNTING" -v du_capability="$DU_CAPABILITY" '
    function quote(s,    i,c,r) {
        r="\""
        for(i=1;i<=length(s);i++) {
            c=substr(s,i,1)
            if(c=="\\" || c=="\"") r=r "\\" c
            else if(c=="\t") r=r "\\t"
            else if(c~/[[:cntrl:]]/) r=r "?"
            else r=r c
        }
        return r "\""
    }
    function number(x) {return (x~/^-?[0-9]+$/?sprintf("%.0f",x+0):"null")}
    function size(n,    i) {
        if(n=="" || n=="-") return "unavailable"
        for(i=1; (n>=1024 || n<=-1024) && i<6; i++) n/=1024
        return sprintf(i==1?"%.0f %s":"%.1f %s",n,unit[i])
    }
    function percentage(part,whole) {
        if(part=="" || part=="-" || whole<=0) return "-"
        return sprintf("%.0f",100*part/whole)
    }
    function mask(path) {
        if(path=="" || path=="-") return path
        if(!redact) return path
        if(!(path in aliases)) aliases[path]="path-" ++alias_count
        return aliases[path]
    }
    function within(path,base) {
        return base!="" && base!="-" && (path==base || index(path,(base=="/"?base:base "/"))==1)
    }
    function parent(path) {
        if(path=="/") return ""
        sub(/\/[^\/]+$/,"",path)
        return path==""?"/":path
    }
    function policy(code,risk,confidence,recover,reason,method,impact,again) {
        risks[code]=risk; confidences[code]=confidence; reclaimable[code]=recover
        reasons[code]=reason; methods[code]=method; impacts[code]=impact; regen[code]=again
    }
    function rank(group,key,value,max,    i,j) {
        j=rank_count[group]+1
        if(j>max) j=max
        else rank_count[group]=j
        if(rank_key[group,j]!="" && value<=rank_value[group,j]) return
        for(i=j;i>1 && value>rank_value[group,i-1];i--) {
            rank_key[group,i]=rank_key[group,i-1]
            rank_value[group,i]=rank_value[group,i-1]
        }
        rank_key[group,i]=key; rank_value[group,i]=value
    }
    function build_group(kind) {
        if(kind~/^(DL_DIR|downloads)$/) return "build_downloads"
        if(kind~/^(SSTATE_DIR|sstate-cache)$/) return "build_sstate"
        if(kind~/^(work|sysroots-components)$/) return "build_work"
        if(kind~/^(deploy|DEPLOY_DIR|DEPLOY_DIR_IMAGE)$/) return "firmware"
        if(kind~/^(BUILDHISTORY_DIR|log|buildhistory|buildstats)$/) return "build_history"
        if(kind~/^(TMPDIR|tmp)$/) return "build_tree"
        if(kind=="build") return "build_environment"
        return ""
    }
    function container_name(path,    p,i,name) {
        if(path in log_owner) return log_owner[path]
        p=path
        for(i=0;i<64 && p!="";i++) {
            if(p in upper_owner) return upper_owner[p]
            p=parent(p)
        }
        return ""
    }
    function kernel_release(path,    p,version) {
        p=path
        if(sub(/^\/(usr\/)?lib\/modules\//,"",p)) {sub(/\/.*/,"",p); return p}
        if(sub(/^\/boot\/(vmlinuz-|vmlinux-|Image-|initrd\.img-|initramfs-)/,"",p) && p!~/\//) {
            sub(/\.img$/,"",p)
            return p
        }
        return ""
    }
    function manager_bytes(label,    value,i,units,factor) {
        sub(/[[:space:]].*/,"",label)
        if(!match(label,/^[0-9]+(\.[0-9]+)?/)) return "-"
        value=substr(label,1,RLENGTH)+0; label=tolower(substr(label,RLENGTH+1))
        split("b kb mb gb tb pb eb",units," "); factor=1
        for(i=1;i<=7;i++) {
            if(label==units[i]) return sprintf("%.0f",value*factor)
            factor*=1000
        }
        return "-"
    }
    function classify(p,bytes,mount,    name,root,i,best,key,lower) {
        name=p; sub(/^.*\//,"",name)
        lower=tolower(name)
        if(within(p,apt_archives)) {
            if(parent(p)==apt_archives && name~/\.(deb|udeb)$/) return "apt_archives" SUBSEP apt_archives
            return ""
        }
        if(within(p,apt_lists)) return "apt_lists" SUBSEP apt_lists
        if(bytes>=67108864 && (p in log_owner || (name~/-json\.log(\.[0-9]+)?$/ &&
            (within(p,manager_root["docker"]) || within(p,"/var/lib/docker")))))
            return "container_log" SUBSEP p
        if(name~/^core(\.|$)/ && (within(p,manager_root["docker"]) || within(p,manager_root["containerd"]) ||
            within(p,"/var/lib/docker") || within(p,"/var/lib/containerd"))) return "container_core" SUBSEP p
        if(within(p,"/var/log/journal") && name~/@.*\.journal$/)
            return "journal_archive" SUBSEP "/var/log/journal"
        if(within(p,"/var/log/journal")) return ""
        if(within(p,"/run/log/journal") && name~/@.*\.journal$/)
            return "journal_archive" SUBSEP "/run/log/journal"
        if(within(p,"/run/log/journal")) return ""
        if(within(p,"/var/log") && name~/(\.[0-9]+(\.[A-Za-z0-9]+)?|[-.][0-9]{8}|\.gz|\.xz|\.zst|\.old)$/)
            return "rotated_logs" SUBSEP "/var/log"
        if(within(p,"/var/crash") || within(p,"/var/lib/systemd/coredump"))
            return "crash" SUBSEP (within(p,"/var/crash")?"/var/crash":"/var/lib/systemd/coredump")
        if(within(p,"/mnt/update")) return "firmware" SUBSEP "/mnt/update"
        if(within(p,"/var/lib/swupdate")) return "firmware" SUBSEP "/var/lib/swupdate"
        if(within(p,"/var/lib/rauc")) return "firmware" SUBSEP "/var/lib/rauc"
        if(lower~/\.(raucb|swu|mender|wic)(\.gz|\.xz|\.zst)?$/) return "firmware" SUBSEP p
        if(p~/^\/boot\/(vmlinuz|vmlinux|Image|initrd.img|initramfs)[-\.]/) {
            key=(kernel_release(p)==kernel?"running_kernel":"other_kernel")
            return key SUBSEP p
        }
        if(within(p,"/boot") || p~/^\/(lib|usr\/lib)\/modules\//) return ""
        if(within(p,manager_root["docker"]) || within(p,manager_root["containerd"]) ||
            p~/^\/var\/lib\/docker\// || p~/^\/var\/lib\/containers\/storage\// ||
            p~/\/\.local\/share\/(docker|containers\/storage)\// || p~/^\/var\/lib\/containerd\//) {
            root=p
            if(match(p,/\/(volumes|containers|overlay-containers|image|overlay|overlay2|buildkit|snapshots|content)\//))
                root=substr(p,1,RSTART+RLENGTH-2)
            else if(match(p,/\/(docker|containers\/storage|containerd)\//)) root=substr(p,1,RSTART+RLENGTH-2)
            else if(within(p,manager_root["docker"])) root=manager_root["docker"]
            else if(within(p,manager_root["containerd"])) root=manager_root["containerd"]
            name=root; sub(/^.*\//,"",name)
            if(name=="volumes") return "container_volumes" SUBSEP root
            if(name=="buildkit") return "container_build_cache" SUBSEP root
            if(name~/^(containers|overlay-containers)$/) return "container_state" SUBSEP root
            return "container_layers" SUBSEP root
        }
        for(i=1;i<=build_root_count;i++) {
            root=build_roots[i]
            if(length(root)>length(best) && within(p,root)) best=root
        }
        if(best!="") {
            if(build_codes[best]=="build_work" && p~/\/temp\/(log|run)\.[^\/]+$/)
                return "build_history" SUBSEP best
            return build_codes[best] SUBSEP best
        }
        if(p~/^\/var\/cache\/(dnf|yum|zypp|opkg|apk)\//) {
            root=p; sub(/^\/var\/cache\//,"",root); sub(/\/.*/,"",root)
            return "package_cache" SUBSEP ("/var/cache/" root)
        }
        if(within(p,"/tmp") || within(p,"/var/tmp"))
            return "temporary" SUBSEP (within(p,"/tmp")?"/tmp":"/var/tmp")
        if(match(p,/\/(\.cache|\.npm\/_cacache|\.ccache)\//))
            return "application_cache" SUBSEP substr(p,1,RSTART+RLENGTH-2)
        if(p~/^\/var\/cache\/[^\/]+\//) {
            root=substr(p,12); sub(/\/.*/,"",root)
            return "application_cache" SUBSEP ("/var/cache/" root)
        }
        if(bytes>=67108864 && lower~/(\.tar(\.gz|\.bz2|\.xz|\.zst)?|\.tgz|\.zip|\.bak|\.backup|\.iso|\.img|\.qcow2|\.vmdk|\.vhdx?)$/)
            return "large_archive" SUBSEP p
        return ""
    }
    function record_candidate(mount,code,p,bytes,scan,eligible,    key) {
        key=mount SUBSEP code SUBSEP p
        if(!(key in candidate_size)) {
            if(candidate_count>=2000) {candidate_limit=1; return}
            candidate_keys[++candidate_count]=key
            candidate_mount[key]=mount; candidate_code[key]=code; candidate_path[key]=p
        }
        candidate_size[key]+=bytes
        if(eligible) candidate_estimate[key]+=bytes
        if(scan!="") candidate_scans[key SUBSEP scan]=1
    }
    function scan_state(s) {
        if(scan_status[s]=="complete" && hardlink_limited[s]) return "hardlink_limit"
        if(probe_status["scan:" s]=="insufficient_permissions") return "insufficient_permissions"
        if(scan_status[s]=="complete" && probe_status["scan:" s]!="ok") return "partial"
        return scan_status[s]
    }
    function account_state(mount,    status) {
        status=probe_status["accounting:" mount]
        if(status=="insufficient_permissions" || status=="timeout") return status
        if(native_state[mount]=="ok" && status!="ok") return (status==""?"interrupted":status)
        return native_state[mount]==""?"not_measured":native_state[mount]
    }
    function estimate(key,    mount) {
        mount=candidate_mount[key]
        if(!reclaimable[candidate_code[key]] || access[mount]!="writable" || fs[mount]!~/^ext[234]$/ ||
            !(key in candidate_estimate) || limited_recovery[key]) return "-"
        return sprintf("%.0f",candidate_estimate[key])
    }
    BEGIN {
        split("B KiB MiB GiB TiB PiB",unit," ")
        split("LOW REVIEW HIGH UNKNOWN",risk_order," ")
        apt_archives="/var/cache/apt/archives"; apt_lists="/var/lib/apt/lists"
        policy("apt_archives","LOW","HIGH",1,"Downloaded package archives","Review the configured archive cache and run apt-get clean if copies are dispensable.","Offline reinstalls or rollbacks may require downloading packages again.","conditional")
        policy("apt_lists","REVIEW","HIGH",1,"APT repository indexes","Check whether apt-get distclean is supported and confirm repository access before considering it.","Package resolution will need refreshed indexes. Offline use may break.","conditional")
        policy("journal_archive","REVIEW","HIGH",0,"Archived journal files","Review retention and use the journal manager vacuum policy for archived files.","Historical incident and compliance evidence can be lost.","no")
        policy("rotated_logs","REVIEW","MEDIUM",0,"Files with rotated log naming","Review the applicable logrotate policy and retention requirements.","Historical logs can be lost, including incident evidence.","no")
        policy("crash","REVIEW","HIGH",0,"Crash and core dump storage","Review retained dumps using the platform crash reporting tool.","Debugging evidence can be lost.","no")
        policy("temporary","REVIEW","MEDIUM",0,"Temporary directory contents","Review owners and active references. Use the site temporary-file policy.","Active jobs or services may still be using these files.","unknown")
        policy("application_cache","REVIEW","MEDIUM",0,"Path resembles an application or development cache","Use the application cache management feature after identifying the owner.","Cached data might need regeneration or downloading. Some files may be required offline.","conditional")
        policy("package_cache","REVIEW","MEDIUM",0,"Package manager cache directory","Use the installed package manager cache cleanup operation after verifying its scope.","Offline package operations may need fresh downloads or metadata.","conditional")
        policy("large_archive","UNKNOWN","LOW",0,"Large archive, disk image or backup by name and size","Confirm ownership, retention and restore requirements before considering removal.","May be an irreplaceable backup, VM disk or recovery artifact.","unknown")
        policy("firmware","HIGH","MEDIUM",0,"Firmware, deployment or staging evidence","Confirm update, rollback and recovery needs with the system owner.","Removal can prevent updates, rollback, recovery or reproducible releases.","unknown")
        policy("running_kernel","HIGH","HIGH",0,"Boot artifact matches the running kernel","Preserve the running kernel and its boot files.","Removal can prevent subsequent boots or recovery.","conditional")
        policy("other_kernel","HIGH","MEDIUM",0,"Installed kernel boot artifact","Review running and fallback kernels with the package manager and boot configuration.","Removal can eliminate a fallback boot path.","conditional")
        policy("container_volumes","HIGH","MEDIUM",0,"Container volume storage","Preserve persistent volumes and check references and backup status with the manager.","Volumes can contain persistent application data.","unknown")
        policy("container_state","HIGH","MEDIUM",0,"Container writable state or logs","Review container ownership and stopped/running state through the manager.","Removal can destroy container state or logs.","unknown")
        policy("container_layers","REVIEW","MEDIUM",0,"Images or shared container layer storage","Review image and snapshot references through the container manager.","Required images may need fetching again. Layer space can be shared.","conditional")
        policy("container_build_cache","REVIEW","MEDIUM",0,"Container build cache storage","Use the builder cache management feature after identifying active builders.","Future builds may need to rerun work or fetch dependencies.","conditional")
        policy("container_log","REVIEW","HIGH",0,"Oversized container log","Review the container logging driver and rotation configuration with the service owner.","Logs may contain incident evidence. Retention changes can require a planned container replacement.","no")
        policy("container_core","REVIEW","MEDIUM",0,"Possible container core dump","Confirm the process and preserve relevant crash evidence before applying a retention policy.","Removal can destroy debugging evidence.","no")
        policy("build_downloads","REVIEW","MEDIUM",0,"Yocto source download directory","Confirm other builds using the cache and availability of all sources.","Offline builds can stop working. Private or withdrawn sources may be impossible to retrieve.","conditional")
        policy("build_sstate","REVIEW","MEDIUM",0,"Yocto shared state directory","Review shared users and apply the project cache retention policy.","Future and concurrent builds can lose cached task results.","conditional")
        policy("build_work","HIGH","MEDIUM",0,"Configured work or sysroot storage","Confirm build activity and use a project-approved targeted cleanup after stopping the relevant build.","Removing files can invalidate in-flight builds and force rebuilds.","conditional")
        policy("build_tree","HIGH","MEDIUM",0,"Files under the build temporary tree","Review individual build components. Preserve the active build tree.","Whole-tree removal can invalidate active builds and discard outputs.","conditional")
        policy("build_environment","REVIEW","HIGH",0,"Files within an identified configured build outside separately classified components","Confirm with the build owner before reviewing files for cleanup.","An inactive process snapshot does not establish that build state is obsolete.","conditional")
        policy("build_history","REVIEW","MEDIUM",0,"Build logs, statistics or history","Retain the evidence needed for traceability before applying build retention policy.","Release traceability or failure diagnostics can be lost.","no")
        policy("deleted_open","HIGH","HIGH",0,"An unlinked regular inode remains open","Ask the process owner to review open handles and close them through normal application operation.","A forced restart can interrupt work or cause downtime.","no")
        policy("apt_autoremove","HIGH","MEDIUM",0,"APT simulation proposed removing these packages","Review the simulated package list and installed/running kernel dependencies.","Packages may still be operationally required. Installed-Size cannot predict reclaimed space.","conditional")
    }
    $1=="H" {started=$2; host=$3; kernel=$4; mode=$5; uid=$6; redact=$7; capability=$8; next}
    $1=="Z" {ended=$2; next}
    $1=="M" {
        id=$2; mids[++mount_count]=id
        major[id]=$3; mounted[id]=$4; mount_root[id]=$5; fs[id]=$6; device[id]=$7
        access[id]=$8; kind[id]=$9; options[id]=$10; upper[id]=$11; view[id]=$12
        next
    }
    $1=="U" {
        id=$2; capacity[id]=$3; used[id]=$4; available[id]=$5; reserved[id]=$6
        itotal[id]=$7; iused[id]=$8; iavailable[id]=$9; statdev[id]=$10; origin[id]=$11
        next
    }
    $1=="E" {reserved_config[$2]=$3; superblock_capacity[$2]=$4; next}
    $1=="J" {if($2=="ARCHIVES") apt_archives=$3; else if($2=="LISTS") apt_lists=$3; next}
    $1=="W" {manager_root[$2]=$3; next}
    $1=="X" {
        i=++manager_count; manager_type[i]=$2; manager_total[i]=$3; manager_active[i]=$4
        manager_size[i]=$5; manager_reclaim[i]=$6; next
    }
    $1=="Ximage" {i=++image_count; image_name[i]=$2; image_id[i]=$3; image_size[i]=$4; next}
    $1=="Xvolume" {volumes[++volume_count]=$2; next}
    $1=="Xnamespace" {namespaces[++namespace_count]=$2; next}
    $1=="Xctr" {i=++ctr_count; ctr_namespace[i]=$2; ctr_kind[i]=$3; ctr_name[i]=$4; ctr_state[i]=$5; next}
    $1=="Xcontainer" {
        i=++container_count; c_name[i]=$2; c_image[i]=$3; c_state[i]=$4; c_log[i]=$5
        c_upper[i]=$6; c_driver[i]=$7; c_maxsize[i]=$8; c_maxfiles[i]=$9
        if($5!="-") log_owner[$5]=$2
        if($6!="-") upper_owner[$6]=$2
        next
    }
    $1=="O" {
        if($2~/^upper_filesystem:/) {id=substr($2,18); upper_mount[id]=$3}
        else release[$2]=$3
        next
    }
    $1=="Y" {yocto[$2]=$3; next}
    $1=="B" {
        if(b_seen[$0]++) next
        if($2~/^(DL_DIR|downloads|SSTATE_DIR|sstate-cache)$/ && $3~/^\// &&
            $5~/^(declared_path|conventional_directory)$/) {
            shared_key=build_group($2) SUBSEP $3
            i=shared_location[shared_key]
            if(!i) shared_location[shared_key]=i=b_count+1
            if($6!="-" && !shared_association[i,$6]++)
                associated_build[i,++associated_count[i]]=$6
            if(i<=b_count) {
                if($5=="declared_path" && b_status[i]!="declared_path") {
                    b_kind[i]=$2; b_source[i]=$4; b_status[i]=$5; b_build[i]=$6
                }
                next
            }
        }
        i=++b_count; b_kind[i]=$2; b_path[i]=$3; b_source[i]=$4; b_status[i]=$5; b_build[i]=$6
        code=build_group($2)
        if(code!="" && $3~/^\// && $5~/^(inspection_only|declared_path|observed_subdirectory|conventional_directory)$/) {
            if(!($3 in build_codes)) build_roots[++build_root_count]=$3
            if(!($3 in build_codes) || $5!="conventional_directory") build_codes[$3]=code
        }
        next
    }
    $1=="T" {scope_mount[$3]=$2; next}
    $1=="NR" {native_operand[$3]=$2; next}
    $1=="NS" {native_state[$2]=$3; native_rc[$2]=$4; next}
    $1=="NT" {walked[$2]=1; sample[$2]=$3+0; next}
    $1=="N" {directory_mount[$3]=$2; dir_bytes[$3]=$4+0; next}
    $1=="V" {
        builds[++build_count]=$2; build_owner[$2]=$3; build_activity[$2]=$4; build_lock[$2]=$5
        next
    }
    $1=="F" || $1=="AF" {
        mount=$2; scan=$3; path=$10; bytes=$8+0; apparent=$9+0
        if($1=="AF" && $4=="d") {apt_scan[path]=scan; next}
        if($4!="d" && $7>1) {
            if((mount SUBSEP $5 SUBSEP $6) in hardlink) next
            if(hardlink_count>=150000) {hardlink_limited[scan]=1; next}
            hardlink[mount,$5,$6]=1; hardlink_count++
        }
        if(accounting=="find_fallback") {
            walked[mount]=1
            sample[mount]+=bytes; sample_scan[scan]+=bytes
            # The fallback rolls up disjoint scopes without visiting them twice.
            dir=($4=="d"?path:parent(path))
            while(within(dir,mounted[mount])) {
                above=parent(dir)
                if((dir in scope_mount) || (dir in upper_owner) || above==mounted[mount]) {
                    directory_mount[dir]=mount; dir_bytes[dir]+=bytes; dir_apparent[dir]+=apparent
                }
                if(dir==mounted[mount]) break
                dir=above
            }
        }
        if($4!="f") next
        if(path in log_owner) log_bytes[path]=bytes
        release_name=kernel_release(path)
        if(release_name!="") {
            kernel_groups[release_name]=1
            kernel_allocated[release_name,mount]+=bytes
            kernel_scans[release_name,mount,scan]=1
        }
        if(++scan_files[scan]<=file_limit) {
            previous=rank_count["file" mount]
            if(previous<10 || bytes>rank_value["file" mount,10]) {
                if(previous==10) {
                    displaced=rank_key["file" mount,10]
                    delete file_bytes[displaced]; delete file_apparent[displaced]
                }
                file_key=mount SUBSEP path
                file_bytes[file_key]=bytes; file_apparent[file_key]=apparent
                rank("file" mount,file_key,bytes,10)
            }
        } else {
            file_discovery_limited[scan]=1
        }
        result=classify(path,(bytes>apparent?bytes:apparent),mount)
        if(result!="") {
            split(result,classified,SUBSEP)
            eligible=($7==1)
            if(accounting=="native_du" && reclaimable[classified[1]]) eligible=(eligible && $1=="AF")
            if(classified[1]=="apt_lists") {
                name=path; sub(/^.*\//,"",name)
                eligible=(eligible && parent(path)==apt_lists &&
                    name~/_(Packages|Sources|Translation-[A-Za-z0-9_-]+|Contents-[A-Za-z0-9_-]+|Components-[A-Za-z0-9_-]+)(\.(gz|xz|lz4|zst|bz2))?$/)
            }
            record_candidate(mount,classified[1],classified[2],bytes,scan,eligible)
        }
        next
    }
    $1=="S" {
        s=$2; scans[++scan_count]=s; scan_mount[s]=$3; scan_path[s]=$4; scan_status[s]=$5; scan_entries[s]=$6; scan_pass[s]=$7
        if($7=="apt") apt_scan[$4]=s
        if($4==mounted[$3]) root_scan[$3]=s
        next
    }
    $1=="D" {
        if(deleted_seen[$5,$6]++) next
        if($5!=statdev[$2]) {deleted_unmapped++; next}
        i=++deleted_count; deleted_mount[i]=$2; deleted_pid[i]=$3; deleted_path[i]=$4; deleted_bytes[i]=$7
        deleted_total[$2]+=$7
        record_candidate($2,"deleted_open",$4,$7,"",0)
        next
    }
    $1=="P" {
        if(!($2 in probe_status)) probes[++probe_count]=$2
        probe_status[$2]=$3; probe_rc[$2]=$4; probe_messages[$2]=$5
        next
    }
    $1=="A" {i=++apt_count; apt_pkg[i]=$2; apt_safety[i]=$3; next}
    $1=="G" {i=++pkg_count; pkg[i]=$2; pkg_version[i]=$3; pkg_bytes[i]=$4; next}
    $1=="K" {
        i=++kernel_count; kernel_pkg[i]=$2; kernel_version[i]=$3; kernel_bytes[i]=$4
        kernel_safety[i]=$5; kernel_release_name[i]=$6; kernel_kind[i]=$7
        if($6!="-") kernel_groups[$6]=1
        next
    }
    $1=="L" {i=++recovery_count; recovery_slot[i]=$2; recovery_device[i]=$3; recovery_source[i]=$4; next}

    function directory_status(path,mount,    i,s,best,route) {
        if(accounting=="native_du") {
            if(!(path in directory_mount) || directory_mount[path]!=mount) return "unmeasured"
            if(account_state(mount)=="ok" || (account_state(mount)=="redacted" && path!="/"))
                return "complete_visible"
            return "partial"
        }
        best=0
        for(i=1;i<=scan_count;i++) {
            s=scans[i]
            if(scan_mount[s]!=mount) continue
            if(within(scan_path[s],path) && scan_state(s)!="complete") return "partial"
            if(within(path,scan_path[s]) && length(scan_path[s])>best) {
                best=length(scan_path[s]); route=s
            }
        }
        if(!best || scan_state(route)!="complete" || (redact && path=="/")) return "partial"
        return "complete_visible"
    }

    function unaccounted(id) {
        if(coverage[id]=="complete_visible" && kind[id]=="local" && mounted[id]!="" &&
            mount_root[id]=="/" && fs[id]~/^ext[234]$/ && used[id]!="" && used[id]>=sample[id])
            return sprintf("%.0f",used[id]-sample[id])
        return "-"
    }

    function allocated(path) {
        return (directory_mount[path]!=""?sprintf("%.0f",dir_bytes[path]):"-")
    }

    function exclusive(path,mount) {
        if(accounting!="native_du" || directory_status(path,mount)!="complete_visible" ||
            dir_bytes[path]<named_children_bytes[path]) return "-"
        return sprintf("%.0f",dir_bytes[path]-named_children_bytes[path])
    }

    function prepare(    key,i,mount,s,category,bytes,parts,group,n,path,above,result) {
        if(accounting=="native_du") {
            for(path in scope_mount) if(path in directory_mount) {
                mount=directory_mount[path]
                for(above=parent(path); within(above,mounted[mount]); above=parent(above))
                    if((above in directory_mount) && directory_mount[above]==mount) {
                        # Every retained ancestor up to the nearest named scope
                        # must eliminate this independently reported child.
                        named_children_bytes[above]+=dir_bytes[path]
                        if(above in scope_mount) break
                    }
            }
            for(path in directory_mount) {
                if(path in build_codes) {
                    record_candidate(directory_mount[path],build_codes[path],path,0,"",0)
                    continue
                }
                if(!(path in scope_mount) && !(parent(path) in scope_mount)) continue
                result=classify(path "/.",0,directory_mount[path])
                split(result,parts,SUBSEP)
                if(parts[2]==path && parts[1]!="apt_lists") record_candidate(directory_mount[path],parts[1],path,0,"",0)
            }
        }
        for(key in directory_mount) {
            mount=directory_mount[key]
            if(key!=mounted[mount]) {
                if(parent(key)==mounted[mount]) rank("top" mount,key,dir_bytes[key],8)
                else rank("dir" mount,key,dir_bytes[key],8)
            }
        }
        for(key in candidate_scans) {
            split(key,parts,SUBSEP)
            if(scan_state(parts[4])!="complete") limited_candidate[parts[1] SUBSEP parts[2] SUBSEP parts[3]]=1
        }
        for(key in kernel_scans) {
            split(key,parts,SUBSEP)
            if(scan_state(parts[3])!="complete") kernel_partial[parts[1],parts[2]]=1
        }
        if(apt_count) {
            record_candidate("-","apt_autoremove","APT simulation",0,"",0)
            candidate_size["-" SUBSEP "apt_autoremove" SUBSEP "APT simulation"]="-"
        }
        for(i=1;i<=candidate_count;i++) {
            key=candidate_keys[i]; mount=candidate_mount[key]; category=candidate_code[key]; path=candidate_path[key]
            if(candidate_size[key]>0) classified_status[key]=(limited_candidate[key]?"partial":"observed")
            if((path in directory_mount) && directory_mount[path]==mount) {
                candidate_classified[key]=candidate_size[key]
                candidate_size[key]=dir_bytes[path]
                limited_candidate[key]=(directory_status(path,mount)!="complete_visible")
            }
            if(reclaimable[category])
                limited_recovery[key]=(limited_candidate[key] || (accounting=="native_du" && scan_state(apt_scan[path])!="complete"))
            bytes=estimate(key)
            if(bytes=="-") {
                unknown[mount,risks[category]]++
                rank("review",key,candidate_size[key]+0,40)
            } else {
                risk_total[mount,risks[category]]+=bytes
                rank("quantified",key,bytes+0,40)
            }
        }
        for(group=1;group<=2;group++) {
            key=(group==1?"quantified":"review")
            for(i=1;i<=rank_count[key] && n<40;i++) rank_key["candidate",++n]=rank_key[key,i]
        }
        rank_count["candidate"]=n
        for(mount in walked) {
            if(accounting=="native_du" && !(mounted[mount] in directory_mount))
                coverage[mount]=(mode=="quick" && account_state(mount)~/^(ok|redacted)$/?"targeted":"partial")
            else coverage[mount]=directory_status(mounted[mount],mount)
        }
        for(mount in view) if(view[mount]=="backing_only")
            container_views[upper_mount[mount]!=""?upper_mount[mount]:"unknown"]++
    }

    function historical(path) {
        return build_activity[path]=="unobserved" && build_lock[path]=="absent"
    }

    function protected_build_scope(path) {
        return build_codes[path]~/^(build_downloads|build_sstate|firmware|build_history|build_environment)$/
    }

    function review_ceiling(path,mount,    child,above,protected,total) {
        if(accounting!="native_du" || !historical(path) || directory_status(path,mount)!="complete_visible")
            return "-"
        total=dir_bytes[path]
        for(child in scope_mount) {
            if(!(child in directory_mount) || directory_mount[child]!=mount || child==path ||
                !within(child,path) || !protected_build_scope(child)) continue
            protected=0
            for(above=parent(child); above!=path; above=parent(above))
                if(protected_build_scope(above)) {protected=1; break}
            if(!protected) total-=dir_bytes[child]
        }
        return (total>=0?sprintf("%.0f",total):"-")
    }

    function build_condition(path) {
        if(!historical(path)) return "Preserve observed active or locked builds and confirm build ownership."
        return "Confirm the build is obsolete and idle with its owner. Preserve release artifacts, logs and rollback inputs, check external hard links, and review shared caches separately."
    }

    function json_containers(    i,id,path,name,state,sep) {
        printf "],\"container_storage\":{\"locations\":["
        sep=""
        for(name in manager_root) {
            printf "%s{\"manager\":%s,\"path\":%s}",sep,quote(name),quote(mask(manager_root[name])); sep=","
        }
        printf "],\"docker_space\":["
        for(i=1;i<=manager_count;i++) printf "%s{\"category\":%s,\"objects\":%s,\"active\":%s,\"manager_reported_bytes\":%s,\"manager_reported_reclaimable_bytes\":%s,\"size_label\":%s,\"reclaimable_label\":%s}",(i>1?",":""),quote(manager_type[i]),number(manager_total[i]),number(manager_active[i]),number(manager_bytes(manager_size[i])),number(manager_bytes(manager_reclaim[i])),quote(manager_size[i]),quote(manager_reclaim[i])
        printf "],\"images\":["
        for(i=1;i<=image_count;i++) printf "%s{\"name\":%s,\"id\":%s,\"manager_reported_bytes_including_shared_layers\":%s}",(i>1?",":""),quote(mask(image_name[i])),quote(mask(image_id[i])),number(manager_bytes(image_size[i]))
        printf "],\"volumes\":["
        for(i=1;i<=volume_count;i++) printf "%s%s",(i>1?",":""),quote(mask(volumes[i]))
        printf "],\"containerd_namespaces\":["
        for(i=1;i<=namespace_count;i++) printf "%s%s",(i>1?",":""),quote(mask(namespaces[i]))
        printf "],\"containerd_objects\":["
        for(i=1;i<=ctr_count;i++) printf "%s{\"namespace\":%s,\"kind\":%s,\"name\":%s,\"task_state\":%s}",(i>1?",":""),quote(mask(ctr_namespace[i])),quote(ctr_kind[i]),quote(mask(ctr_name[i])),quote(ctr_state[i])
        printf "],\"containers\":["
        for(i=1;i<=container_count;i++) {
            path=c_upper[i]; id=directory_mount[path]; state=(id!=""?directory_status(path,id):"unmeasured")
            printf "%s{\"name\":%s,\"image\":%s,\"state\":%s,\"log_path\":%s,\"writable_layer_path\":%s,\"writable_layer_allocated_bytes\":%s,\"writable_layer_measurement\":%s,", (i>1?",":""),quote(mask(c_name[i])),quote(mask(c_image[i])),quote(c_state[i]),quote(mask(c_log[i])),quote(mask(path)),number(id!=""?sprintf("%.0f",dir_bytes[path]):"-"),quote(state)
            printf "\"log_allocated_bytes\":%s,\"log_driver\":%s,\"log_rotation_max_size\":%s,\"log_rotation_max_files\":%s}",number(c_log[i] in log_bytes?sprintf("%.0f",log_bytes[c_log[i]]):"-"),quote(c_driver[i]),quote(c_maxsize[i]),number(c_maxfiles[i])
        }
        printf "],\"merged_views_by_backing_filesystem\":["
        sep=""
        for(id in container_views) {
            printf "%s{\"backing_mount_id\":%s,\"excluded_views\":%d}",sep,(id=="unknown"?"null":quote(id)),container_views[id]; sep=","
        }
        printf "]}"
    }

    function json_report(    i,j,id,k,row,path,level,key,sep,alloc,est,s,section,name,mount) {
        printf "{\n  \"schema_version\":2,\n  \"script_version\":%s,\n  \"started_utc\":%s,\n  \"finished_utc\":%s,\n",quote(version),quote(started),quote(ended)
        printf "  \"mode\":%s,\"redacted\":%s,\"build_host\":%s,\"scanner\":%s,\"accounting_backend\":%s,\"du_capability\":%s,\n",quote(mode),(redact?"true":"false"),(build_host?"true":"false"),quote(capability),quote(accounting),quote(du_capability)
        printf "  \"system\":{\"hostname\":%s,\"kernel\":%s,\"uid\":%s,\"distribution_id\":%s,\"distribution_version\":%s,\"distribution\":%s,\"build_system\":%s,\"build_system_evidence\":%s},\n",quote(host),quote(kernel),(redact?"null":number(uid)),quote(release["ID"]),quote(release["VERSION_ID"]),quote(release["PRETTY_NAME"]),quote("openembedded" in yocto?"openembedded":"unknown"),quote(yocto["openembedded"])
        printf "  \"filesystems\":["
        for(i=1;i<=mount_count;i++) {
            id=mids[i]; j=(used[id]!=""?used[id]+available[id]:"-")
            printf "%s\n    {\"id\":%s,\"mount\":%s,\"device\":%s,\"major_minor\":%s,\"mount_root\":%s,\"type\":%s,\"access\":%s,\"persistence\":%s,\"view\":%s,\"mount_options\":%s,\"overlay_upper\":%s,\"overlay_upper_mount_id\":%s,", (i>1?",":""),quote(id),quote(mask(mounted[id])),quote(mask(device[id])),quote(major[id]),quote(mask(mount_root[id])),quote(fs[id]),quote(access[id]),quote(kind[id]),quote(view[id]),(redact || view[id]=="backing_only"?"null":quote(options[id])),(upper[id]=="-"?"null":quote(mask(upper[id]))),(upper_mount[id]!=""?quote(upper_mount[id]):"null")
            printf "\"capacity_bytes\":%s,\"used_bytes\":%s,\"available_bytes\":%s,\"free_unavailable_bytes\":%s,\"used_percent\":%s,\"inodes_total\":%s,\"inodes_used\":%s,\"inodes_available\":%s,\"inode_used_percent\":%s,\"measurement\":%s,",number(capacity[id]),number(used[id]),number(available[id]),number(reserved[id]),number(percentage(used[id],j)),number(itotal[id]),number(iused[id]),number(iavailable[id]),number(percentage(iused[id],itotal[id])),quote(origin[id])
            printf "\"observed_allocated_bytes\":%s,\"walk_coverage\":%s,\"unaccounted_bytes\":%s,\"deleted_open_observed_bytes\":%s,",number(id in walked?sprintf("%.0f",sample[id]):"-"),quote(id in walked?coverage[id]:"not_measured"),number(unaccounted(id)),number(id in deleted_total?sprintf("%.0f",deleted_total[id]):"-")
            printf "\"accounting_status\":%s,\"accounting_exit_code\":%s,\"ext_configured_reserve_bytes\":%s,\"ext_superblock_capacity_bytes\":%s}",quote(accounting=="native_du"?account_state(id):id in walked?coverage[id]:"not_measured"),number(native_rc[id]),number(reserved_config[id]),number(superblock_capacity[id])
        }
        printf "\n  ],\"accounting_operands\":["
        sep=""
        for(path in native_operand) {
            printf "%s{\"mount_id\":%s,\"path\":%s,\"inclusive_allocated_bytes\":%s}",sep,quote(native_operand[path]),quote(mask(path)),number(allocated(path))
            sep=","
        }
        printf "],\"scans\":["
        for(i=1;i<=scan_count;i++) {
            s=scans[i]
            printf "%s{\"mount_id\":%s,\"path\":%s,\"purpose\":%s,\"status\":%s,\"entries\":%s,\"exclusive_allocated_bytes\":%s,\"file_discovery_limited\":%s}",(i>1?",":""),quote(scan_mount[s]),quote(mask(scan_path[s])),quote(scan_pass[s]),quote(scan_state(s)),number(scan_entries[s]),number(s in sample_scan?sprintf("%.0f",sample_scan[s]):"-"),(file_discovery_limited[s] || (scan_pass[s]=="files" && scan_state(s)!="complete")?"true":"false")
        }
        printf "],\"largest_consumers\":["
        sep=""
        for(i=1;i<=mount_count;i++) {
            id=mids[i]
            for(section=1;section<=3;section++) {
                row=(section==1?"top":section==2?"dir":"file")
                for(j=1;j<=rank_count[row id];j++) {
                    key=rank_key[row id,j]; split(key,k,SUBSEP)
                    if(row!="file") {
                        path=key
                        alloc=dir_bytes[key]; est=(accounting=="native_du"?"-":sprintf("%.0f",dir_apparent[key]))
                    } else {path=k[2]; alloc=file_bytes[key]; est=sprintf("%.0f",file_apparent[key])}
                    printf "%s\n    {\"mount_id\":%s,\"kind\":%s,\"path\":%s,\"allocated_bytes\":%.0f,\"apparent_bytes\":%s,\"measurement_status\":%s,\"exclusive_attributed_bytes\":%s,\"top_level\":%s}",sep,quote(id),quote(row=="file"?"file":"directory"),quote(mask(path)),alloc,number(est),quote(row=="file"?"observed_file":directory_status(path,id)),number(row=="file"?"-":exclusive(path,id)),(row=="top"?"true":"false")
                    sep=","
                }
            }
        }
        printf "\n  ],\"cleanup_candidates\":["
        for(i=1;i<=rank_count["candidate"];i++) {
            key=rank_key["candidate",i]; row=candidate_code[key]; id=candidate_mount[key]
            printf "%s\n    {\"id\":%s,\"category\":%s,\"mount_id\":%s,\"resource\":%s,\"allocated_bytes\":%s,\"estimated_recoverable_bytes\":%s,\"risk\":%s,\"confidence\":%s,",(i>1?",":""),quote(sprintf("C%03d",i)),quote(row),(id=="-"?"null":quote(id)),quote(row=="apt_autoremove"?candidate_path[key]:mask(candidate_path[key])),number(candidate_size[key]=="-"?"-":sprintf("%.0f",candidate_size[key])),number(estimate(key)),quote(risks[row]),quote(limited_candidate[key]?"LOW":confidences[row])
            if(row=="apt_archives") condition="Confirm configured archive scope and that cached packages and downloads in progress are dispensable."
            else if(row=="apt_lists") condition="Confirm distclean support and repository access. The estimate excludes release and signature metadata."
            else if(row=="build_environment") condition=build_condition(candidate_path[key])
            else condition="Verify ownership, retention and active references before removal."
            printf "\"identification_confidence\":%s,\"size_confidence\":%s,\"measurement_status\":%s,\"recovery_conditions\":%s,",quote(confidences[row]),quote(candidate_size[key]=="-"?"UNKNOWN":limited_candidate[key]?"LOW":"HIGH"),quote(candidate_size[key]=="-"?"unmeasured":limited_candidate[key]?"partial":"measured"),quote(condition)
            path=candidate_path[key]
            printf "\"allocation_scope\":%s,\"classified_observed_bytes\":%s,\"classified_measurement_status\":%s,\"exclusive_attributed_bytes\":%s,\"conditional_review_ceiling_bytes\":%s,",quote(key in candidate_classified?"inclusive_directory":candidate_size[key]=="-"?"unmeasured":"classified_observation"),number(candidate_classified[key]>0?sprintf("%.0f",candidate_classified[key]):"-"),quote(classified_status[key]),number(key in candidate_classified?exclusive(path,id):"-"),number(row=="build_environment"?review_ceiling(path,id):"-")
            printf "\"reason\":%s,\"evidence\":%s,\"recommendation\":%s,\"consequences\":%s,\"regeneration\":%s,\"container\":%s}",quote(reasons[row]),quote(row=="deleted_open"?"/proc fd metadata":row=="apt_autoremove"?"apt-get simulation":key in candidate_classified?"directory accounting":limited_candidate[key]?"partial file evidence":"allocated blocks of observed inodes"),quote(methods[row]),quote(impacts[row]),quote(regen[row]),quote(mask(container_name(path)))
        }
        printf "\n  ],\"estimated_recovery_by_filesystem_and_risk\":["
        sep=""
        for(i=0;i<=mount_count;i++) {
            id=(i==0?"-":mids[i])
            for(j=1;j<=4;j++) {
                level=risk_order[j]
                if(!((id SUBSEP level) in risk_total) && !((id SUBSEP level) in unknown)) continue
                printf "%s{\"mount_id\":%s,\"risk\":%s,\"estimated_bytes\":%s,\"unestimated_candidates\":%d}",sep,(id=="-"?"null":quote(id)),quote(level),number((id SUBSEP level) in risk_total?sprintf("%.0f",risk_total[id,level]):"-"),unknown[id,level]
                sep=","
            }
        }
        printf "],\"build_locations\":["
        for(i=1;i<=b_count;i++) {
            path=b_path[i]; id=directory_mount[path]
            printf "%s{\"kind\":%s,\"path\":%s,\"evidence\":%s,\"status\":%s,\"build\":%s,\"allocated_bytes\":%s,\"measurement_status\":%s,\"exclusive_attributed_bytes\":%s,\"associated_builds\":[",(i>1?",":""),quote(b_kind[i]),quote(mask(path)),quote(mask(b_source[i])),quote(b_status[i]),quote(mask(b_build[i])),number(allocated(path)),quote(id!=""?directory_status(path,id):"unmeasured"),number(id!=""?exclusive(path,id):"-")
            for(j=1;j<=associated_count[i];j++) printf "%s%s",(j>1?",":""),quote(mask(associated_build[i,j]))
            printf "]}"
        }
        printf "],\"build_environments\":["
        for(i=1;i<=build_count;i++) {
            path=builds[i]; id=directory_mount[path]
            printf "%s{\"path\":%s,\"owner_uid\":%s,\"bitbake_process\":%s,\"lock_file\":%s,\"allocated_bytes\":%s,\"measurement_status\":%s,\"exclusive_attributed_bytes\":%s,\"conditional_review_ceiling_bytes\":%s,\"review_conditions\":%s}",(i>1?",":""),quote(mask(path)),number(redact?"-":build_owner[path]),quote(build_activity[path]),quote(build_lock[path]),number(allocated(path)),quote(id!=""?directory_status(path,id):"unmeasured"),number(id!=""?exclusive(path,id):"-"),number(id!=""?review_ceiling(path,id):"-"),quote(build_condition(path))
        }
        printf "],\"largest_installed_packages\":["
        for(i=1;i<=pkg_count;i++) printf "%s{\"name\":%s,\"version\":%s,\"installed_size_bytes\":%s}",(i>1?",":""),quote(pkg[i]),quote(pkg_version[i]),number(pkg_bytes[i])
        printf "],\"apt_simulated_removals\":["
        for(i=1;i<=apt_count;i++) printf "%s{\"name\":%s,\"assessment\":%s}",(i>1?",":""),quote(apt_pkg[i]),quote(apt_safety[i])
        printf "],\"installed_kernel_packages\":["
        for(i=1;i<=kernel_count;i++) printf "%s{\"name\":%s,\"version\":%s,\"installed_size_bytes\":%s,\"assessment\":%s,\"kernel_release\":%s,\"package_kind\":%s}",(i>1?",":""),quote(kernel_pkg[i]),quote(kernel_version[i]),number(kernel_bytes[i]),quote(kernel_safety[i]),(kernel_release_name[i]=="-"?"null":quote(kernel_release_name[i])),quote(kernel_kind[i])
        printf "],\"kernel_groups\":["
        sep=""
        for(name in kernel_groups) {
            printf "%s{\"release\":%s,\"assessment\":%s,\"filesystem_allocations\":[",sep,quote(name),quote(name==kernel?"running_protected":"potential_fallback")
            row=""
            for(j=1;j<=mount_count;j++) {
                mount=mids[j]
                if(!((name SUBSEP mount) in kernel_allocated)) continue
                printf "%s{\"mount_id\":%s,\"allocated_bytes\":%.0f,\"measurement_status\":%s}",row,quote(mount),kernel_allocated[name,mount],quote(kernel_partial[name,mount]?"partial":"observed")
                row=","
            }
            printf "]}"; sep=","
        }
        json_containers()
        printf ",\"protected_partition_evidence\":["
        for(i=1;i<=recovery_count;i++) printf "%s{\"label\":%s,\"device\":%s,\"evidence\":%s}",(i>1?",":""),quote(mask(recovery_slot[i])),quote(mask(recovery_device[i])),quote(recovery_source[i])
        printf "],\"deleted_open_files\":["
        for(i=1;i<=deleted_count && i<=50;i++) printf "%s{\"mount_id\":%s,\"pid\":%s,\"path\":%s,\"allocated_bytes\":%s}",(i>1?",":""),quote(deleted_mount[i]),(redact?"null":number(deleted_pid[i])),quote(mask(deleted_path[i])),number(deleted_bytes[i])
        printf "],\"probes\":["
        for(i=1;i<=probe_count;i++) {
            key=probes[i]
            printf "%s{\"name\":%s,\"status\":%s,\"exit_code\":%s,\"diagnostic_count\":%d}",(i>1?",":""),quote(key),quote(probe_status[key]),number(probe_rc[key]),probe_messages[key]
        }
        printf "],\"warnings\":["
        for(i=1;i<=warning_count;i++) printf "%s%s",(i>1?",":""),quote(warnings[i])
        printf "],\"next_steps\":[%s,\"Confirm retention, active users and backups before applying any cleanup method.\"]\n}\n",quote(follow_up())
    }

    function follow_up(    id,status) {
        if(mode=="quick") return "Use a focused deep audit if a filesystem-wide measurement is needed."
        for(id in view) {
            if(view[id]!="selected") continue
            status=(accounting=="native_du"?account_state(id):probe_status["scan:" root_scan[id]])
            if(status=="insufficient_permissions") return "Check access to unreadable directories before reconciling the filesystem total."
            if(status=="timeout" || status=="budget_exhausted") return "Compare the affected mount with a dedicated native du run during a quiet period. Exclude descendant mounts."
        }
        if(build_count) return "Ask build owners to verify obsolete builds, release retention and shared cache users. Verify external hard links before estimating recovery."
        if(manager_count) return "Review inactive images and cache references in the container manager before considering recovery."
        return "Review the largest measured consumers and investigate any filesystem gap with filesystem-specific tools."
    }
    function probe_label(key,    name) {
        if(index(key,"accounting:")==1) return "Directory accounting at " mask(mounted[substr(key,12)])
        if(index(key,"capacity:")==1) return "Capacity for " mask(mounted[substr(key,10)])
        if(index(key,"ext_reserve:")==1) return "Ext reserve for " mask(mounted[substr(key,13)])
        if(index(key,"scan_root:")==1) return "Filesystem walk at " mask(mounted[substr(key,11)])
        if(index(key,"candidate_scope:")==1) return "Cleanup scope " mask(substr(key,17))
        if(index(key,"build_scope:")==1) return "Build scope " mask(substr(key,13))
        if(index(key,"container_scope:")==1) return "Container store " mask(substr(key,17))
        if(index(key,"build_discovery:")==1) return "Build discovery at " mask(substr(key,17))
        if(key=="docker_manager") return "Local Docker manager"
        if(key=="containerd_manager") return "Local containerd manager"
        gsub(/_/," ",key)
        return key
    }
    function probe_reason(status) {
        if(status=="insufficient_permissions") return "access denied; review privileges and directory permissions"
        if(status=="daemon_not_visible") return "daemon not visible in this process namespace"
        if(status=="timeout") return "time budget expired; use a narrower scope"
        if(status=="killed") return "command received SIGKILL, possibly after its time budget expired"
        if(status=="entry_limit" || status=="scan_limit" || status=="view_limit") return "collection budget reached"
        if(status=="missing_command" || status=="missing_capability") return "required local command or feature is unavailable"
        if(status=="outside_selected_views") return "outside the selected filesystem views"
        if(status=="command_failure") return "the command failed; see verbose or JSON probe evidence"
        if(status=="warning") return "the command reported diagnostics; see verbose or JSON probe evidence"
        if(status=="unavailable" || status=="missing_or_inaccessible") return "source unavailable"
        if(status=="missing_totals") return "one or more directory totals were unavailable"
        if(status=="boundary_limit") return "mount exclusions exceeded the safe argument budget"
        if(status=="budget_exhausted") return "walk budget elapsed before the scope started"
        if(status=="interrupted") return "command interrupted before completing the measurement"
        return status
    }
    function text_report(    i,j,id,k,row,path,key,s,use_percent,inode_percent,printed,level,reason,n,group,mount,name) {
        printf "Linux storage audit %s (%s)  %s UTC\n%s  kernel %s  %s\n",version,mode,started,host,kernel,release["PRETTY_NAME"]
        if("openembedded" in yocto) printf "OpenEmbedded evidence  %s\n",yocto["openembedded"]
        printf "\n1. Filesystem attention\n"
        n=0
        for(i=1;i<=mount_count;i++) {
            id=mids[i]
            if(view[id]~/^(backing_only|duplicate_view)$/) continue
            use_percent=percentage(used[id],(id in used?used[id]+available[id]:0))
            inode_percent=percentage(iused[id],itotal[id])
            if(!verbose && n>=12) continue
            n++
            printf "  %s  %s  %s",mask(mounted[id]),fs[id],access[id]
            if(used[id]!="") printf "  used %s/%s (%s%%), available %s",size(used[id]),size(capacity[id]),use_percent,size(available[id])
            else printf "  capacity unavailable"
            if(inode_percent!="-" && (verbose || inode_percent>=85)) printf ", inodes used %s%%",inode_percent
            print ""
            if(verbose && !redact) printf "    Device %s, mount options %s\n",device[id],options[id]
            if(reserved[id]!="" && reserved[id]!="-" && reserved[id]>0)
                printf "    %s free but unavailable to unprivileged writers.\n",size(reserved[id])
            if(reserved_config[id]!="")
                printf "    Configured ext reserve %s. Review reserve policy separately from file cleanup.\n",size(reserved_config[id])
            if(id in walked) printf "    Accounted %s (%s).",size(sample[id]),coverage[id]
            if(unaccounted(id)!="-") printf " Unaccounted allocated space %s.",size(unaccounted(id))
            if(id in deleted_total) printf " Held by deleted files %s.",size(deleted_total[id])
            if(id in walked || id in deleted_total) print ""
        }
        if(!n) print "  No filesystem capacity could be assessed."
        for(id in container_views)
            printf "  %d merged container views excluded; backing filesystem %s.\n",container_views[id],
                (id=="unknown"?"unresolved in this namespace":mask(mounted[id]))

        printf "\n2. Conditional recovery by filesystem and risk\n"
        printed=0
        for(i=0;i<=mount_count;i++) {
            id=(i==0?"-":mids[i])
            for(j=1;j<=4;j++) {
                level=risk_order[j]
                if(!((id SUBSEP level) in risk_total) && !((id SUBSEP level) in unknown)) continue
                printed++
                printf "  %s  %s  %s potentially recoverable, %d unquantified\n",
                    (id=="-"?"filesystem unavailable":mask(mounted[id])),level,
                    size((id SUBSEP level) in risk_total?risk_total[id,level]:"-"),unknown[id,level]
            }
        }
        if(!printed) print "  No recovery estimates available for the measured scope."
        if(manager_count) {
            print "  Docker manager-reported reclaimable storage"
            for(i=1;i<=manager_count;i++) printf "    %s  %s reclaimable of %s reported.\n",manager_type[i],manager_reclaim[i],manager_size[i]
        }

        printf "\n3. Ranked cleanup opportunities\n"
        if(!rank_count["candidate"]) print "  None identified in the observed scope."
        for(i=1;i<=rank_count["candidate"] && (i<=12 || verbose);i++) {
            key=rank_key["candidate",i]; row=candidate_code[key]
            printf "  %s  %s",risks[row],(row=="apt_autoremove"?candidate_path[key]:mask(candidate_path[key]))
            if(container_name(candidate_path[key])!="") printf "  container %s",mask(container_name(candidate_path[key]))
            printf "\n    %s %s (%s).",size(candidate_size[key]),(key in candidate_classified?"inclusive allocation":"classified allocation"),(candidate_size[key]=="-"?"unmeasured":limited_candidate[key]?"partial":"measured")
            if(estimate(key)!="-") printf " Conditional recovery %s.",size(estimate(key))
            if(row=="build_environment" && review_ceiling(candidate_path[key],candidate_mount[key])!="-")
                printf " Conditional review ceiling %s.",size(review_ceiling(candidate_path[key],candidate_mount[key]))
            print ""
            printf "    %s %s\n",methods[row],impacts[row]
            if(row=="build_environment") printf "    %s\n",build_condition(candidate_path[key])
        }
        if(rank_count["candidate"]>12 && !verbose) print "  Use --verbose or JSON for more candidates."

        printf "\n4. Largest directory consumers\n"
        printed=0
        for(i=1;i<=mount_count;i++) {
            id=mids[i]
            for(j=1;j<=rank_count["top" id] && (j<=4 || verbose);j++) {
                path=rank_key["top" id,j]
                printf "  %s  %s allocated (%s, top level)\n",mask(path),size(dir_bytes[path]),directory_status(path,id)
                printed++
            }
            for(j=1;j<=rank_count["dir" id] && (j<=4 || verbose);j++) {
                path=rank_key["dir" id,j]
                printf "  %s  %s allocated (%s)\n",mask(path),size(dir_bytes[path]),directory_status(path,id)
                printed++
            }
            if(verbose) for(j=1;j<=rank_count["file" id] && j<=5;j++) {
                key=rank_key["file" id,j]; split(key,k,SUBSEP)
                printf "  %s  %s allocated, %s apparent (observed file)\n",mask(k[2]),size(file_bytes[key]),size(file_apparent[key])
            }
        }
        if(!printed) print "  No directory measurements available."

        printf "\n5. System-specific findings\n"
        printed=0
        for(i=1;i<=build_count;i++) {
            path=builds[i]; id=directory_mount[path]; printed++
            printf "  Build %s: %s (%s), BitBake activity %s, lock file %s.\n",mask(path),
                size(id!=""?dir_bytes[path]:"-"),(id!=""?directory_status(path,id):"unmeasured"),build_activity[path],build_lock[path]
        }
        for(i=1;i<=b_count;i++) if(verbose || b_kind[i]~/^(DL_DIR|SSTATE_DIR|TMPDIR|DEPLOY_DIR|DEPLOY_DIR_IMAGE)$/) {
            path=b_path[i]; id=directory_mount[path]; printed++
            printf "  %s %s: %s%s",b_kind[i],mask(path),b_status[i],(id!=""?", " size(dir_bytes[path]) " (" directory_status(path,id) ")":"")
            if(associated_count[i]) {
                printf ", %d associated build(s)",associated_count[i]
                if(verbose) for(j=1;j<=associated_count[i];j++) printf "%s%s",(j==1?" (":", "),mask(associated_build[i,j])
                if(verbose) printf ")"
            }
            print "."
        }
        if(ctr_count) {printf "  Containerd: %d image and container records in the bounded inventory.\n",ctr_count; printed++}
        for(i=1;i<=container_count;i++) if(verbose || c_state[i]~/^(exited|dead|created)$/ ||
            log_bytes[c_log[i]]>=67108864) {
            path=c_upper[i]; id=directory_mount[path]; printed++
            printf "  Container %s (%s): writable layer %s (%s), log %s; driver %s, max-size %s, max-file %s.\n",
                mask(c_name[i]),c_state[i],size(id!=""?dir_bytes[path]:"-"),
                (id!=""?directory_status(path,id):"unmeasured"),
                size(c_log[i] in log_bytes?log_bytes[c_log[i]]:"-"),c_driver[i],c_maxsize[i],c_maxfiles[i]
        }
        for(name in kernel_groups) {
            printed++
            printf "  Kernel %s: %s.\n",name,(name==kernel?"running, protect":"potential fallback, review")
            if(verbose) for(j=1;j<=mount_count;j++) {
                id=mids[j]
                if((name SUBSEP id) in kernel_allocated)
                    printf "    %s: %s observed boot/modules allocation (%s).\n",mask(mounted[id]),size(kernel_allocated[name,id]),(kernel_partial[name,id]?"partial":"observed")
            }
        }
        if(apt_count) {
            printed++
            printf "  APT simulated %d removals. Review packages and fallback kernels before any removal.\n",apt_count
            if(verbose) for(i=1;i<=apt_count;i++) printf "    %s  %s\n",apt_pkg[i],apt_safety[i]
        }
        if(verbose) {
            for(i=1;i<=pkg_count && i<=5;i++) printf "  %s  %s declared installed size\n",pkg[i],size(pkg_bytes[i])
            for(i=1;i<=kernel_count;i++) if(kernel_kind[i]=="metapackage") printf "  %s  kernel tracking metapackage\n",kernel_pkg[i]
        }
        if(recovery_count) {
            printed++
            printf "  Protected update or recovery evidence: %d records. Confirm the role of each slot before removal.\n",recovery_count
            if(verbose) for(i=1;i<=recovery_count;i++) printf "    %s  %s  %s\n",mask(recovery_slot[i]),mask(recovery_device[i]),recovery_source[i]
        }
        if(!printed) print "  No system-specific findings in the selected scope."

        printf "\n6. Coverage and follow-up\n"
        n=0
        if(accounting=="native_du") {
            print "  Directory accounting uses native du. File discovery is separately bounded."
            for(i=1;i<=mount_count;i++) {
                id=mids[i]; reason=account_state(id)
                if(view[id]=="selected" && (verbose || reason!="ok"))
                    printf "  %s directory accounting: %s%s\n",mask(mounted[id]),probe_reason(reason),(native_rc[id]+0?", exit " native_rc[id]:"")
            }
        } else printf "  Directory accounting uses the find fallback (%s).\n",du_capability
        for(i=1;i<=scan_count;i++) {
            s=scans[i]
            if(verbose || (scan_state(s)!="complete" && n<10)) {
                if(scan_state(s)!="complete") n++
                printf "  %s %s: %s (%d entries).",mask(scan_path[s]),(scan_pass[s]=="files"?"file discovery":scan_pass[s]=="apt"?"APT file eligibility":"walk"),probe_reason(scan_state(s)),scan_entries[s]
                if(s in sample_scan) printf " Accounted in this scope %s.",size(sample_scan[s])
                if(file_discovery_limited[s]) printf " File list sampled."
                print ""
            }
        }
        for(i=1;i<=probe_count;i++) {
            key=probes[i]
            if(!verbose && (index(key,"scan:")==1 || key~/^ext_reserve:/ || probe_status[key]=="ok")) continue
            if(!verbose && key~/^(docker|containerd)_manager$/ && !("docker" in manager_root || "containerd" in manager_root)) continue
            if(verbose) printf "  %s: %s (%d diagnostics)\n",key,probe_status[key],probe_messages[key]
            else if(n++<15) printf "  %s: %s.\n",probe_label(key),probe_reason(probe_status[key])
        }
        if(n>=10 && !verbose) print "  More coverage detail is available with --verbose or --format json."
        for(i=1;i<=warning_count;i++) if(verbose || i<=2) printf "  %s\n",warnings[i]
        printf "  %s\n",follow_up()
        print "  Confirm retention, active users and backups before applying any cleanup method."
    }

    END {
        prepare()
        warnings[++warning_count]="Partial accounting is an observed lower bound for allocated blocks. Reconciliation is shown only for eligible complete filesystem walks."
        warnings[++warning_count]="Conditional recovery is based on measured eligible blocks. Manager-reported reclaimable storage is kept separate."
        if(("docker" in manager_root || "containerd" in manager_root) && !manager_count)
            warnings[++warning_count]="Container directory evidence is available without manager-reported usage. Confirm object references and retention in the manager."
        if("openembedded" in yocto || recovery_count) warnings[++warning_count]="Preserve update staging, inactive slots and recovery images until their role is verified."
        if(deleted_unmapped) warnings[++warning_count]="Some deleted file locations could not be matched to the observed filesystem device."
        if(ended=="") warnings[++warning_count]="The collection stream ended before all probes completed."
        if(candidate_limit || candidate_count>40 || deleted_count>50) warnings[++warning_count]="Detailed candidate or deleted-file lists were capped."
        if(format=="json") json_report()
        else text_report()
    }'
}

write_report() (
    set -C
    {
        set +C
        chmod 600 "$OUTPUT" || exit 74
        collect | render || exit 74
    } > "$OUTPUT" || exit 75
)

default_output=0
if [ -z "$OUTPUT" ]; then
    default_output=1
    safe_host=$(printf '%s' "$host" | tr -c 'A-Za-z0-9_.-' '_' |
        awk '{sub(/^[._-]+/,""); print substr($0,1,63)}')
    extension=txt; if [ "$FORMAT" = json ]; then extension=json; fi
    mkdir -p ./results || die 'cannot create ./results; use --output - for stdout'
    base=./results/storage-audit-$STAMP.${safe_host:-unknown-host}
    OUTPUT=$base.$extension
    suffix=1
fi
if [ "$OUTPUT" = - ]; then
    collect | render
else
    case "$OUTPUT" in /*) ;; *) OUTPUT=./$OUTPUT ;; esac
    while :; do
        if [ -e "$OUTPUT" ] || [ -L "$OUTPUT" ]; then
            [ "$default_output" = 1 ] || die 'output already exists'
        elif write_report; then
            break
        else
            rc=$?
            if [ "$rc" -ne 75 ] || [ "$default_output" != 1 ] ||
                { [ ! -e "$OUTPUT" ] && [ ! -L "$OUTPUT" ]; }; then
                die 'could not write report; use --output - for stdout'
            fi
        fi
        suffix=$((suffix + 1))
        OUTPUT=$base.$suffix.$extension
    done
    printf 'Report: %s\n' "$OUTPUT" >&2
fi
