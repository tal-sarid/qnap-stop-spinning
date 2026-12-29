#!/bin/sh
# Turns off the swap areas that are only on HDDs, so that swapping cannot wake them. QNAP turns
# them on at every startup. Swap on SSDs stays on. It shows how much memory and swap there is and
# how much swap is left, but does not judge whether that is enough.
#
#   hdd-swap-off.sh [--dry-run]

NAME=hdd-swap-off
DIR=${0%/*}
[ "$DIR" != "$0" ] || DIR=.
. "$DIR/common.sh" || exit 1

case $* in
    '') ;;
    --dry-run) DRY=1 ;;
    *) echo "Usage: $0 [--dry-run]" >&2; exit 2 ;;
esac
if [ "${TEST_UID:-$(id -u)}" != 0 ]; then
    echo "Administrator rights are needed: sudo $0 $*" >&2
    exit 1
fi

SWAPS=$PROC/swaps

gb() { awk -v kb="$1" 'BEGIN { printf "%.1f GB", kb / 1048576 }'; }
memory() { awk -v name="$1:" '$1 == name { print $2 }' "$PROC/meminfo"; }

# What a swap area is on: hdd, ssd, both, or nothing if unknown. It is a RAID or a partition.
swap_type() {
    types=''
    for dir in "$SYSFS/block/$1/slaves"/*; do
        [ -e "$dir" ] || continue
        types="$types $(type_of "$(disk_of "${dir##*/}")")."
    done
    [ -n "$types" ] || types=" $(type_of "$(disk_of "$1")")."
    case $types in
        *' .'*) ;;
        *hdd*ssd*|*ssd*hdd*) echo both ;;
        *hdd*) echo hdd ;;
        *ssd*) echo ssd ;;
    esac
}

is_qts5 || exit 1

total=$(awk 'NR > 1 { sum += $3 } END { printf "%.0f", sum }' "$SWAPS")
used=$(awk 'NR > 1 { sum += $4 } END { printf "%.0f", sum }' "$SWAPS")
memory="Memory: $(gb "$(memory MemTotal)"), $(gb "$(memory MemAvailable)") available"
log "$memory"
log "Swap: $(gb "$total"), $(gb "$used") used"

result=0
left=$total
done=''
# In one list, because the file changes while swap areas are turned off
for area in $(awk 'NR > 1 { print $1 "|" $2 "|" $3 "|" $4 }' "$SWAPS"); do
    IFS='|' read -r path kind size in_use <<X
$area
X
    description="$path ($(gb "$size"), $(gb "$in_use") used)"
    if [ "$kind" != partition ]; then
        log "$description is a file and stays on. It is not checked whether it is on an HDD"
        continue
    fi
    case $(swap_type "${path##*/}") in
        hdd) ;;
        ssd) log "$description is on SSDs and stays on"; continue ;;
        both) log "$description is on HDDs and SSDs and stays on, so it can still wake the HDDs"; continue ;;
        *) log "$description stays on, because its disks are unknown"; continue ;;
    esac
    if [ -n "$DRY" ]; then
        log "$description is on HDDs and would be turned off"
    elif swapoff "$path"; then
        log "$description was on HDDs and is turned off"
    else
        # Also when its contents do not fit in the memory and the other swap areas
        problem "could not turn off HDD swap $path"
        result=1
        continue
    fi
    left=$((left - size))
    done="$done $path"
done

if [ "$left" -gt 0 ]; then left=$(gb "$left"); else left=none; fi
if [ -n "$DRY" ]; then log "Swap that would be left: $left"; else log "Swap left: $left"; fi
[ -z "$done" ] || event "HDD swap is turned off:$done. $memory. Swap left: $left" "$INFO"
exit $result
