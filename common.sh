# Shared by the scripts in this folder. It does nothing on its own.
# The scripts set DIR (this folder) and NAME (for the logs) before they load it.
# The variables with a default can be replaced by the tests.
# shellcheck shell=sh disable=SC2034

PATH=${TEST_PATH:-/bin:/sbin:/usr/bin:/usr/sbin:/usr/local/bin}
SYSFS=${SYSFS:-/sys}
PROC=${PROC:-/proc}
RUN=${RUN:-/var/run}
WRITE_LOG=${WRITE_LOG:-/sbin/write_log}
WARNING=2               # message types of QNAP's event log
INFO=4
DRY=''                  # set: only show what would be done, and log nothing
NO_EVENTS=''            # set: nothing goes to QNAP's event log

MIN_SSDS=2
CACHE_VOLUMES=''
SETTINGS=${SETTINGS:-$DIR/settings.conf}
# Without the extra characters that Windows editors put at the end of lines
[ ! -r "$SETTINGS" ] || eval "$(tr -d '\r' < "$SETTINGS")"

log() {
    echo "$*"
    [ -n "$DRY" ] || logger -t "$NAME" "$*" 2>/dev/null
}

# QNAP's own event log (QuLog Center), for problems and one message per successful run
event() {
    [ -n "$DRY$NO_EVENTS" ] || [ ! -x "$WRITE_LOG" ] || "$WRITE_LOG" "[$NAME] $1" "$2" >/dev/null 2>&1
}

problem() {
    log "PROBLEM: $*"
    event "$*" "$WARNING"
}

is_qts5() {
    version=$(getcfg System Version 2>/dev/null)
    if grep -q zfs "$PROC/filesystems" 2>/dev/null; then
        problem "this looks like QuTS hero ${version}, only QTS 5 is supported"
        return 1
    fi
    case $version in 5.*) return 0 ;; esac
    problem "only QTS 5 is supported, this is ${version:-an unknown version}"
    return 1
}

# The disk that a partition is on
disk_of() {
    for dir in "$SYSFS"/block/*/"$1"; do
        [ -d "$dir" ] || continue
        dir=${dir%/*}
        echo "${dir##*/}"
        return
    done
}

# hdd, ssd, or nothing if unknown
type_of() {
    case $(cat "$SYSFS/block/$1/queue/rotational" 2>/dev/null) in
        1) echo hdd ;;
        0) echo ssd ;;
    esac
}
