#!/bin/sh
# Keeps the folder listings of the HDD volumes in memory, so that apps which only look for new or
# changed files do not wake the HDDs. (Opening a file still does.) Set CACHE_VOLUMES in settings.conf.
#
#   cache-listings.sh            list everything (every few minutes). Reads only what is not in
#                                memory yet, so it normally does not touch the HDDs
#   cache-listings.sh check      list everything twice, show how long each took, and tell whether
#                                this NAS needs the daily renew
#   cache-listings.sh renew      also renew the "last read" time of all folders (once a day, when
#                                the HDDs are awake anyway). Does nothing on volumes that don't need it
#
# Why renew: Linux saves when a folder was last read, but only if the saved time is over a day old
# or the folder has changed since. That write wakes the HDDs, at a different time for each folder.
# Renewing all of them together prevents that. It is done through a temporary second view of the
# volume, in which Linux always saves the time, so the settings of the volume itself stay as they are.
# Volumes that never save these times (noatime) don't need it.

NAME=cache-listings
DIR=${0%/*}
[ "$DIR" != "$0" ] || DIR=.
. "$DIR/common.sh" || exit 1

# Without links, as in the list of mounts
VIEW=$(cd "$RUN" && pwd -P)/cache-listings.view
LOCK=$RUN/cache-listings.lock
MOUNTS=$PROC/mounts

# Mount options of a folder, empty if nothing is mounted there
options() { awk -v dir="$1" '$2 == dir { o = $4 } END { print o }' "$MOUNTS"; }

# When Linux saves the last read times of folders: never, daily (see above) or always
saves_times() {
    case ",$(options "$1")," in
        *,ro,*|*,noatime,*|*,nodiratime,*) echo never ;;
        *,relatime,*) echo daily ;;
        *) echo always ;;
    esac
}

# The size makes find look at every file, and not just at the names
list() { $low_priority find "$1" -xdev -size +0 | wc -l | tr -d ' '; }

# Same as "mount -o remount,bind,strictatime", which QNAP's old mount does not know (it ignores
# the option). MS_BIND limits the change to the view: without it, the whole volume would be changed.
always_save_times() {
    python -c '
import ctypes, os, sys
MS_REMOUNT, MS_BIND, MS_STRICTATIME = 32, 4096, 1 << 24
libc = ctypes.CDLL(None, use_errno=True)
flags = ctypes.c_ulong(MS_REMOUNT | MS_BIND | MS_STRICTATIME)
if libc.mount(None, sys.argv[1].encode(), None, flags, None) != 0:
    sys.exit("mount: " + os.strerror(ctypes.get_errno()))
' "$1"
}

# Never deletes anything: rmdir only removes an empty folder
close_view() {
    [ -z "$(options "$VIEW")" ] || umount "$VIEW" || return 1
    [ ! -d "$VIEW" ] || rmdir "$VIEW"
}

list_volume() {
    count=$(list "$1")
    [ "$count" -gt 0 ] || { problem "nothing was listed in $1"; return 1; }
    echo "$1: $count files and folders listed"
}

now() { cut -d ' ' -f 1 "$PROC/uptime"; }

check_volume() {
    start=$(now)
    list_volume "$1" || return 1
    middle=$(now)
    list "$1" >/dev/null
    echo "$start $middle $(now)" |
        awk '{ printf "  first time:  %.2f seconds\n  second time: %.2f seconds\n", $2 - $1, $3 - $2 }'
    if [ "$(saves_times "$1")" = daily ]; then
        echo "  renew:       needed, this volume saves when folders were last read"
    else
        echo "  renew:       not needed, this volume does not save when folders were last read"
    fi
}

renew_volume() {
    if [ "$(saves_times "$1")" = never ]; then
        log "$1: renew is not needed, this volume does not save when folders were last read"
        return 0
    fi
    close_view || { problem "could not close the view of an earlier run"; return 1; }
    mkdir "$VIEW" && mount --bind "$1" "$VIEW" || { problem "could not open a second view of $1"; return 1; }
    always_save_times "$VIEW" || { problem "could not change the settings of the second view of $1"; return 1; }
    if [ -z "$(options "$VIEW")" ] || [ "$(saves_times "$VIEW")" != always ]; then
        problem "the second view of $1 does not save the last read times"
        return 1
    fi
    count=$(list "$VIEW")
    close_view || { problem "could not close the second view of $1"; return 1; }
    [ "$count" -gt 0 ] || { problem "nothing was listed in the second view of $1"; return 1; }
    log "$1: $count files and folders listed, last read times renewed"
    renewed=1
}

action=${1:-list}
case $#$action in 0list|1check|1renew) ;; *) echo "Usage: $0 [check | renew]" >&2; exit 2 ;; esac
# Only for the daily run, or the event log would fill up
[ "$action" = renew ] || NO_EVENTS=1
if [ "${TEST_UID:-$(id -u)}" != 0 ]; then
    echo "Administrator rights are needed: sudo $0 $*" >&2
    exit 1
fi

# Not every QNAP has these
low_priority=''
! command -v nice >/dev/null 2>&1 || low_priority='nice -n 19'
! command -v ionice >/dev/null 2>&1 || low_priority="$low_priority ionice -c 3"

if [ -z "$CACHE_VOLUMES" ]; then
    problem "CACHE_VOLUMES is not set in settings.conf"
    echo "The volumes of this NAS (choose those on HDDs):"
    awk '$2 ~ /^\/share\/[^\/]*_DATA$/ { print "  " $2 }' "$MOUNTS"
    exit 1
fi

# Only one at a time
tries=0
until mkdir "$LOCK" 2>/dev/null; do
    pid=$(cat "$LOCK/pid" 2>/dev/null)
    if [ -n "$pid" ] && ! kill -0 "$pid" 2>/dev/null; then
        rm -f "$LOCK/pid"               # left behind by a run that was killed
        rmdir "$LOCK" 2>/dev/null
        continue
    fi
    [ "$action" != list ] || { echo "already running"; exit 0; }
    tries=$((tries + 1))
    [ "$tries" -le 300 ] || { problem "another run is still busy"; exit 1; }
    sleep 1
done
echo $$ > "$LOCK/pid"
trap 'close_view; rm -f "$LOCK/pid"; rmdir "$LOCK" 2>/dev/null' EXIT
trap 'exit 1' HUP INT TERM

result=0
renewed=''
for volume in $CACHE_VOLUMES; do
    if [ -z "$(options "$volume")" ]; then
        problem "$volume is not a mounted volume"
        result=1
        continue
    fi
    if [ "$(saves_times "$volume")" = always ]; then
        problem "$volume saves the last read time on every read, so listing it would wake the HDDs each time"
        result=1
        continue
    fi
    "${action}_volume" "$volume" || result=1
done
if [ "$action" = check ] && [ "$result" -eq 0 ]; then
    echo "The first time is longer if the listing was not in memory yet. The second should be short."
    echo "If both are short, it already was in memory."
fi
[ -z "$renewed" ] || [ "$result" -ne 0 ] || event "Last read times of the folders on the HDDs are renewed" "$INFO"
exit $result
