#!/bin/sh
# QNAP mirrors its system area (md9: settings, md13: built-in programs) across all disks and
# writes to it every minute, so the HDDs never sleep. This keeps it on the SSDs only.
#
#   system-mirrors.sh status             show the mirrors, change nothing
#   system-mirrors.sh detach             take the HDDs out (after every startup: QNAP adds them back)
#   system-mirrors.sh attach             put the HDDs back
#   system-mirrors.sh sync               attach, wait for the copy, detach (daily)
#
#   system-mirrors.sh attach --hold      before every firmware update: put the HDDs back and make
#                                        detach and sync do nothing, also after restarts
#   system-mirrors.sh detach --unhold    end the hold and take the HDDs out
#   ... --dry-run                        run all checks and show what would be done, change nothing

NAME=system-mirrors
DIR=${0%/*}
[ "$DIR" != "$0" ] || DIR=.
. "$DIR/common.sh" || exit 1

MIRRORS="md9 md13"
TIMEOUT=1800            # longest wait for a running copy, in seconds
UPDATE_DIR=${UPDATE_DIR:-/mnt/HDA_ROOT/update}
LOCK=$RUN/system-mirrors.lock
HOLD=${HOLD:-$DIR/hold}     # a file next to the scripts, so it is kept after a restart
POLL=${POLL:-5}

# in_sync, spare (being copied), faulty, or nothing if the partition is not in the mirror
member_state() { cat "$SYSFS/block/$1/md/dev-$2/state" 2>/dev/null; }

is_in_sync() { case ",$(member_state "$1" "$2")," in *,in_sync,*) return 0 ;; esac; return 1; }

# The fully synced partitions of a mirror that are on SSDs
healthy_ssds() {
    list=''
    for dir in "$SYSFS/block/$1/md"/dev-*; do
        part=${dir##*/dev-}
        is_in_sync "$1" "$part" || continue
        [ "$(type_of "$(disk_of "$part")")" = ssd ] || continue
        list="$list $part"
    done
    echo "${list# }"
}

# Fills MEMBERS (mirror:partition) with the system partitions of all HDDs, attached or not.
# Every one of them carries the unique ID of its mirror, also after it was detached.
# Other HDDs, such as USB disks, are ignored. Returns 1 for a problem with an HDD, 2 with a mirror.
find_members() {
    MEMBERS=''
    result=0
    mirror_ids=''
    for md in $MIRRORS; do
        if [ "$(cat "$SYSFS/block/$md/md/level" 2>/dev/null)" != raid1 ]; then
            problem "there is no RAID 1 named $md"
            result=2
            continue
        fi
        id=$(mdadm --detail "/dev/$md" 2>/dev/null | awk '$1 == "UUID" { print $3; exit }')
        if [ -z "$id" ]; then
            problem "$md has no ID"
            result=2
            continue
        fi
        mirror_ids="$mirror_ids $md=$id"
    done
    [ "$result" -eq 0 ] || return 2

    for path in "$SYSFS"/block/sd*; do
        disk=${path##*/}
        [ "$(type_of "$disk")" = hdd ] || continue
        case $(readlink -f "$path" 2>/dev/null) in */usb[0-9]*) continue ;; esac
        found=''
        for dir in "$path/$disk"[0-9]*; do
            [ -d "$dir" ] || continue
            part=${dir##*/}
            id=$(mdadm --examine "/dev/$part" 2>/dev/null |
                awk '$1 == "Array" && $2 == "UUID" { print $4; exit } $1 == "UUID" { print $3; exit }')
            [ -n "$id" ] || continue
            for mirror in $mirror_ids; do
                [ "${mirror#*=}" != "$id" ] || found="$found ${mirror%%=*}:$part"
            done
        done
        [ -n "$found" ] || continue
        for md in $MIRRORS; do
            count=0
            for member in $found; do
                [ "${member%%:*}" = "$md" ] || continue
                count=$((count + 1))
                match=$member
            done
            if [ "$count" -eq 1 ]; then
                MEMBERS="$MEMBERS $match"
            else
                problem "$disk has $count partitions that belong to $md, instead of 1"
                result=1
            fi
        done
    done
    if [ -z "$MEMBERS" ]; then
        problem "no HDD belongs to the system mirrors"
        result=1
    fi
    return $result
}

wait_until_idle() {
    waited=0
    for md in $MIRRORS; do
        while [ "$(cat "$SYSFS/block/$md/md/sync_action" 2>/dev/null)" != idle ]; do
            if [ -n "$DRY" ]; then
                log "$md is busy, would wait for it"
                break
            fi
            if [ "$waited" -ge "$TIMEOUT" ]; then
                problem "$md is still busy after $TIMEOUT seconds"
                return 1
            fi
            sleep "$POLL"
            waited=$((waited + POLL))
        done
    done
}

# Watches the disks and not the mirror, because that can look idle between copying two of them
wait_until_copied() {
    waited=0
    while [ "$waited" -lt "$TIMEOUT" ]; do
        copying=''
        for member in $MEMBERS; do
            case ",$(member_state "${member%%:*}" "${member#*:}")," in
                *,faulty,*) ;;
                *,spare,*) copying=1; break ;;
            esac
        done
        [ -n "$copying" ] || return 0
        sleep "$POLL"
        waited=$((waited + POLL))
    done
}

enough_healthy() {
    healthy=$(healthy_ssds "$1" | wc -w | tr -d ' ')
    [ "$healthy" -lt "$MIN_SSDS" ] || return 0
    problem "$1 has $healthy healthy SSDs, at least $MIN_SSDS are needed (MIN_SSDS in settings.conf)"
    return 1
}

# All checks before detaching. Shows every problem, not just the first one.
can_detach() {
    bad=0
    is_qts5 || bad=1
    find_members || bad=1
    case $MIN_SSDS in
        ''|0*|*[!0-9]*) problem "MIN_SSDS in settings.conf must be 1 or more"; bad=1 ;;
        *)
            for md in $MIRRORS; do
                [ ! -d "$SYSFS/block/$md/md" ] || enough_healthy "$md" || bad=1
            done ;;
    esac
    for md in $MIRRORS; do
        [ -d "$SYSFS/block/$md/md" ] || continue
        # Linux notes in the bitmap what changed while a disk is out, and needs it to take the disk back
        case $(cat "$SYSFS/block/$md/md/bitmap/location" 2>/dev/null) in
            ''|none) problem "$md has no bitmap, so detached HDDs could not be put back"; bad=1 ;;
        esac
    done
    if [ -n "$(ls -A "$UPDATE_DIR" 2>/dev/null)" ]; then
        problem "a firmware update is waiting"
        bad=1
    fi
    return $bad
}

detach() {
    # Everything is checked for all mirrors before anything is changed
    if ! can_detach; then
        if [ -n "$DRY" ]; then
            log "NOT COMPATIBLE, or not possible right now: no HDD would be detached"
        else
            problem "no HDD was detached"
        fi
        return 1
    fi
    wait_until_idle || return 1
    count=0
    for member in $MEMBERS; do
        md=${member%%:*}
        part=${member#*:}
        state=$(member_state "$md" "$part")
        # A dry run of sync did not really attach them before
        if [ -z "$state" ] && { [ -z "$DRY" ] || [ "$action" != sync ]; }; then
            log "$md: $part is already detached"
            continue
        fi
        if [ -n "$DRY" ]; then
            log "$md: would detach $part"
            count=$((count + 1))
            continue
        fi
        # Checked once more for each partition, right before it is taken out
        enough_healthy "$md" || return 1
        if [ "$(type_of "$(disk_of "$part")")" != hdd ]; then
            problem "$part is not on an HDD, nothing more is detached"
            return 1
        fi
        case ",$state," in
            *,faulty,*) ;;
            *) mdadm "/dev/$md" --fail "/dev/$part" >/dev/null 2>&1 ;;
        esac
        # The mirror needs a moment to let go of the partition
        try=0
        until mdadm "/dev/$md" --remove "/dev/$part" >/dev/null 2>&1; do
            try=$((try + 1))
            if [ "$try" -ge 10 ]; then
                problem "$md: could not detach $part"
                return 1
            fi
            sleep 1
        done
        log "$md: detached $part"
    done
    [ -n "$DRY" ] || return 0
    for md in $MIRRORS; do
        log "$md: would stay on the SSDs ($(healthy_ssds "$md"))"
    done
    log "COMPATIBLE: $count HDD partitions would be detached"
}

# Less strict than detach: more copies are never worse, so it attaches whatever it can.
# It also works on unsupported systems, because it is the way back to normal.
attach() {
    find_members
    failed=$?
    [ "$failed" -lt 2 ] || return 1
    for member in $MEMBERS; do
        md=${member%%:*}
        part=${member#*:}
        case ",$(member_state "$md" "$part")," in
            ,,) ;;
            *,faulty,*) [ -n "$DRY" ] || mdadm "/dev/$md" --remove "/dev/$part" >/dev/null 2>&1 ;;
            *) log "$md: $part is already attached"; continue ;;
        esac
        if [ -n "$DRY" ]; then
            log "$md: would attach $part"
        elif mdadm "/dev/$md" --re-add "/dev/$part" >/dev/null 2>&1; then
            log "$md: attached $part"
        else
            problem "$md: could not attach $part"
            failed=1
        fi
    done
    [ -z "$DRY" ] || return "$failed"
    wait_until_copied
    for member in $MEMBERS; do
        is_in_sync "${member%%:*}" "${member#*:}" && continue
        problem "${member%%:*}: ${member#*:} is not in sync"
        failed=1
    done
    [ "$failed" -ne 0 ] || log "all HDDs are attached and in sync"
    return "$failed"
}

status() {
    find_members
    result=$?
    for md in $MIRRORS; do
        echo "$md ($(cat "$SYSFS/block/$md/md/sync_action" 2>/dev/null)), healthy on SSDs: $(healthy_ssds "$md")"
        for member in $MEMBERS; do
            [ "${member%%:*}" = "$md" ] || continue
            state=$(member_state "$md" "${member#*:}")
            echo "  HDD ${member#*:}: ${state:-detached}"
        done
    done
    return $result
}

# Only "detach --unhold" ends a hold. If it is forgotten, the HDDs just stay attached.
is_held() { [ -e "$HOLD" ]; }

# Only one run at a time: others wait for their turn
lock() {
    waited=0
    no_pid=0
    until mkdir "$LOCK" 2>/dev/null; do
        pid=$(cat "$LOCK/pid" 2>/dev/null)
        if [ -z "$pid" ]; then
            no_pid=$((no_pid + 1))      # just being created, unless it stays like that
        else
            no_pid=0
        fi
        if [ "$no_pid" -ge 5 ] || { [ -n "$pid" ] && ! kill -0 "$pid" 2>/dev/null; }; then
            rm -f "$LOCK/pid"           # left behind by a run that was killed
            rmdir "$LOCK" 2>/dev/null
            continue
        fi
        [ "$waited" -ne 0 ] || log "waiting for another run to finish"
        if [ "$waited" -ge "$TIMEOUT" ]; then
            problem "another run is still busy after $TIMEOUT seconds"
            exit 1
        fi
        sleep "$POLL"
        waited=$((waited + POLL))
    done
    echo $$ > "$LOCK/pid"
    trap 'rm -f "$LOCK/pid"; rmdir "$LOCK" 2>/dev/null' EXIT
    trap 'exit 1' HUP INT TERM
}

usage() {
    echo "Usage: $0 status | detach [--unhold] | attach [--hold] | sync   [--dry-run]" >&2
    exit 2
}

action=$1
[ $# -eq 0 ] || shift
case $action in status|detach|attach|sync) ;; *) usage ;; esac
hold=''
unhold=''
for option in "$@"; do
    case $action$option in
        *--dry-run) DRY=1 ;;
        attach--hold) hold=1 ;;
        detach--unhold) unhold=1 ;;
        *) usage ;;
    esac
done

# mdadm shows nothing without them, which would look like an incompatible NAS
if [ "${TEST_UID:-$(id -u)}" != 0 ]; then
    echo "Administrator rights are needed: sudo $0 $action $*" >&2
    exit 1
fi

if [ "$action" = status ]; then
    DRY=1
    status
    result=$?
    ! is_held || echo "on hold: detach and sync do nothing. To end the hold: $0 detach --unhold"
    exit $result
fi

[ -n "$DRY" ] || lock

# Checked only now, because a run that we waited for may have set or ended the hold
if [ -n "$unhold" ]; then
    if [ -z "$DRY" ] && ! rm -f "$HOLD"; then
        problem "could not end the hold"
        exit 1
    fi
elif [ "$action" != attach ] && is_held; then
    log "on hold, nothing was done. To end the hold: $0 detach --unhold"
    event "$action was skipped, because the HDDs are on hold in the system mirrors. To end the hold: $0 detach --unhold" "$INFO"
    exit 1
fi
if [ -n "$hold" ] && [ -z "$DRY" ]; then
    if ! echo "Set by attach --hold, ended by detach --unhold" > "$HOLD"; then
        problem "could not set the hold"
        exit 1
    fi
    sync                    # saved to the disks right away, in case the power fails
    log "on hold: detach and sync do nothing until: $0 detach --unhold"
fi

case $action in
    detach) detach && event "HDDs are detached from the system mirrors" "$INFO" ;;
    attach) attach && event "HDDs are attached to the system mirrors and in sync${hold:+, on hold until detach --unhold}" "$INFO" ;;
    # If an HDD did not get its copy, all stay attached, so that the problem is noticed
    sync) attach && detach && event "HDDs are synced and detached from the system mirrors again" "$INFO" ;;
esac
