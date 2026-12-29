#!/bin/bash
# Runs the scripts against a simulated NAS, in temporary folders. Does not touch any real disk.
# See README.md in this folder.
#
#   tests/run.sh [test...]       all tests, or only the named ones. TEST_SHELL sets the shell (default sh)

export MSYS=winsymlinks:sys             # real links when run with Git Bash on Windows
SCRIPTS=$(cd "$(dirname "$0")/.." && pwd)
SHELL_UNDER_TEST=${TEST_SHELL:-sh}

# sda, sdb: HDDs, sdc, sdd: SSDs, sde: USB HDD. md256: swap on HDDs, md321: swap on SSDs
new_nas() {
    mkdir -p "$T"/{bin,ids,update,run,proc,volume/a/b} "$T/sys/block" "$T/usb1/sde/queue" "$T/usb1/sde/sde1"
    for x in a:1 b:1 c:0 d:0; do
        disk=$T/sys/block/sd${x%:*}
        mkdir -p "$disk/queue" "$disk/sd${x%:*}"{1,2,3,4}
        echo "${x#*:}" > "$disk/queue/rotational"
        echo md9-id > "$T/ids/sd${x%:*}1"
        echo data-id > "$T/ids/sd${x%:*}3"
        echo md13-id > "$T/ids/sd${x%:*}4"
    done
    echo 1 > "$T/usb1/sde/queue/rotational"
    ln -s "$T/usb1/sde" "$T/sys/block/sde"
    for md in md9:1 md13:4; do
        dir=$T/sys/block/${md%:*}/md
        mkdir -p "$dir/bitmap"
        echo raid1 > "$dir/level"; echo idle > "$dir/sync_action"; echo +8 > "$dir/bitmap/location"
        for disk in a b c d; do mkdir "$dir/dev-sd$disk${md#*:}"; echo in_sync > "$dir/dev-sd$disk${md#*:}/state"; done
    done
    mkdir -p "$T/sys/block/md256/slaves/"{sda2,sdb2} "$T/sys/block/md321/slaves/"{sdc2,sdd2}
    printf 'Filename Type Size Used Priority\n/dev/md321 partition 8388608 1048576 -2\n/dev/md256 partition 4194304 0 -3\n' > "$T/proc/swaps"
    printf 'MemTotal:       16777216 kB\nMemFree:         1048576 kB\nMemAvailable:    8388608 kB\n' > "$T/proc/meminfo"
    printf 'nodev\tproc\n\text4\n' > "$T/proc/filesystems"
    echo '100.00 1.00' > "$T/proc/uptime"
    echo "/dev/x $T/volume ext4 rw,relatime 0 0" > "$T/proc/mounts"
    echo 5.2.1 > "$T/version"
    echo text > "$T/volume/a/b/file"
    : > "$T/calls"; : > "$T/events"
    printf 'MIN_SSDS=2\r\nCACHE_VOLUMES="%s"\r\n' "$T/volume" > "$T/settings.conf"     # as saved by Windows

    stub logger 'exit 0'
    stub sync 'echo sync >> "$T/calls"'
    stub getcfg 'cat "$T/version"'
    stub write_log 'echo "$2: $1" >> "$T/events"'
    stub swapoff 'echo "swapoff $1" >> "$T/calls"; [ ! -e "$T/swap_refused" ]'
    stub mdadm '
        case $1 in
            --detail) echo "        Version : 1.0"; echo "           UUID : ${2##*/}-id"; exit ;;
            --examine)
                part=${2##*/}; echo "examine $part" >> "$T/calls"
                [ -f "$T/ids/$part" ] || exit 1
                read -r id < "$T/ids/$part"
                if [ -e "$T/old_format" ]; then echo "           UUID : $id"
                else echo "     Array UUID : $id"; echo "    Device UUID : other"; fi
                exit ;;
        esac
        md=${1##*/}; part=${3##*/}; dir=$T/sys/block/$md/md/dev-$part
        echo "$md $2 $part" >> "$T/calls"
        case $2 in
            --fail) echo faulty > "$dir/state" ;;
            --remove)
                [ ! -e "$T/disk_changes" ] || echo 0 > "$T/sys/block/sdb/queue/rotational"
                [ ! -e "$T/busy" ] || { rm "$T/busy"; exit 1; }; [ -d "$dir" ] && rm -r "$dir" ;;
            --re-add)
                [ ! -e "$T/refuse_$part" ] || exit 1
                mkdir -p "$dir"; echo spare > "$dir/state"
                (sleep 2; echo in_sync > "$dir/state") >/dev/null 2>&1 & ;;
        esac'
    stub mount '
        echo "mount $*" >> "$T/calls"; [ ! -e "$T/mount_refused" ] || exit 1
        echo "/dev/x $3 ext4 rw,relatime 0 0" >> "$T/proc/mounts"; echo text > "$3/file"'
    stub umount '
        echo "umount $1" >> "$T/calls"; rm -f "$1/file"
        grep -v " $1 " "$T/proc/mounts" > "$T/m"; cat "$T/m" > "$T/proc/mounts"'
    stub python '[ -e "$T/old_python" ] || sed -i "s#$3 ext4 rw,relatime#$3 ext4 rw#" "$T/proc/mounts"'
}
stub() { printf '#!/bin/sh\n%s\n' "$2" > "$T/bin/$1"; chmod +x "$T/bin/$1"; }

run() {     # script and options: leaves $out and $code
    script=$1; shift
    out=$(T=$T TEST_PATH=$T/bin:/usr/bin:/bin TEST_UID=${uid:-0} SYSFS=$T/sys PROC=$T/proc RUN=$T/run UPDATE_DIR=$T/update \
        HOLD=$T/hold SETTINGS=$T/settings.conf WRITE_LOG=$T/bin/write_log POLL=1 $SHELL_UNDER_TEST "$SCRIPTS/$script.sh" "$@" 2>&1)
    code=$?
}
fail() { echo "  FAILED: $*"; echo "${out//$'\n'/$'\n'    }" | sed '1s/^/    /'; bad=1; }
exits() { [ "$code" = "$1" ] || fail "exit code $code instead of $1"; }
says() { case $out in *"$1"*) ;; *) fail "does not say: $1" ;; esac; }
says_not() { case $out in *"$1"*) fail "says: $1" ;; esac; }
event() { grep -qF -- "$1" "$T/events" || fail "no event: $1"; }
no_events() { [ ! -s "$T/events" ] || fail "events: $(cat "$T/events")"; }
members() {     # members of md9
    now=$(cd "$T/sys/block/md9/md" && echo dev-*)
    [ "$now" = "$1" ] || fail "md9 has $now instead of $1"
}
unchanged() { ! grep -q -- '--fail\|--remove\|--re-add\|swapoff\|mount' "$T/calls" || fail "changed something"; }
ALL='dev-sda1 dev-sdb1 dev-sdc1 dev-sdd1'
SSDS='dev-sdc1 dev-sdd1'

test_detach_attach_sync() {
    run system-mirrors detach; exits 0; members "$SSDS"; event '4: [system-mirrors] HDDs are detached'
    run system-mirrors status; exits 0; says 'healthy on SSDs: sdc1 sdd1'; says 'HDD sda1: detached'
    run system-mirrors attach; exits 0; members "$ALL"; says 'attached and in sync'
    run system-mirrors sync; exits 0; members "$SSDS"; event 'synced and detached'
    ! grep -q sde "$T/calls" || fail "the USB disk was touched"
}
test_mirrors_dry_run() {
    run system-mirrors detach --dry-run; exits 0; says 'COMPATIBLE: 4 HDD partitions'; says 'stay on the SSDs (sdc1 sdd1)'
    run system-mirrors attach --hold --dry-run; exits 0; [ ! -e "$T/hold" ] || fail "hold was set"
    rm -r "$T"/sys/block/md9/md/dev-sd[ab]1 "$T"/sys/block/md13/md/dev-sd[ab]4
    run system-mirrors sync --dry-run; exits 0; says 'would attach sda1'; says 'COMPATIBLE: 4 HDD partitions'
    unchanged; no_events
}
test_mirrors_all_problems_at_once() {
    echo 4.5.4 > "$T/version"; echo none > "$T/sys/block/md9/md/bitmap/location"; echo x > "$T/update/firmware"
    echo faulty > "$T/sys/block/md13/md/dev-sdd4/state"
    run system-mirrors detach --dry-run; exits 1; unchanged; no_events
    says 'only QTS 5 is supported, this is 4.5.4'; says 'md9 has no bitmap'; says 'update is waiting'
    says 'md13 has 1 healthy SSDs'; says 'NOT COMPATIBLE'; says_not ' COMPATIBLE:'
    run system-mirrors detach; exits 1; unchanged; members "$ALL"; event '2: [system-mirrors] no HDD was detached'
}
test_one_ssd() {
    for part in 1 2 3 4; do rm -r "$T/sys/block/sdd/sdd$part"; done
    rm -r "$T/sys/block/md9/md/dev-sdd1" "$T/sys/block/md13/md/dev-sdd4"
    run system-mirrors detach; exits 1; members 'dev-sda1 dev-sdb1 dev-sdc1'
    echo MIN_SSDS=1 > "$T/settings.conf"
    run system-mirrors detach; exits 0; members dev-sdc1
}
test_hdds_only() {
    echo 1 > "$T/sys/block/sdc/queue/rotational"; echo 1 > "$T/sys/block/sdd/queue/rotational"
    for min in 1 0 '' x; do
        echo "MIN_SSDS=$min" > "$T/settings.conf"
        run system-mirrors detach; exits 1; members "$ALL"
    done
    unchanged
}
test_unsupported_can_attach() {
    run system-mirrors detach; exits 0
    printf 'nodev\tzfs\n' > "$T/proc/filesystems"; echo h6.0.0 > "$T/version"
    run system-mirrors attach; exits 0; members "$ALL"
    run system-mirrors detach; exits 1; says 'QuTS hero'; members "$ALL"
}
test_hold() {
    run system-mirrors attach --hold; exits 0; event 'on hold until detach --unhold'
    grep -q '^sync$' "$T/calls" || fail "the hold was not saved to the disks"
    rm -r "$T/run"; mkdir "$T/run"          # emptied by a restart
    run system-mirrors detach; exits 1; members "$ALL"; says 'detach --unhold'
    run system-mirrors sync; exits 1; members "$ALL"; event '4: [system-mirrors] sync was skipped'
    run system-mirrors attach; exits 0
    run system-mirrors status; exits 0; says 'on hold'
    run system-mirrors detach --unhold --dry-run; exits 0; says 'COMPATIBLE'; [ -e "$T/hold" ] || fail "a dry run ended the hold"
    unchanged
    run system-mirrors detach --unhold; exits 0; members "$SSDS"
    run system-mirrors sync; exits 0; members "$SSDS"
    run system-mirrors status; says_not 'on hold'
}
test_hold_not_saved() {
    mkdir "$T/hold"                         # a folder in its place, so the file cannot be written or removed
    run system-mirrors attach --hold; exits 1; event '2: [system-mirrors] could not set the hold'
    run system-mirrors detach --unhold; exits 1; event '2: [system-mirrors] could not end the hold'; members "$ALL"
}
test_failed_copy_keeps_hdds() {
    run system-mirrors detach; exits 0
    : > "$T/refuse_sda1"
    run system-mirrors sync; exits 1; members 'dev-sdb1 dev-sdc1 dev-sdd1'; event 'could not attach sda1'
}
test_mirrors_other_cases() {
    : > "$T/old_format"; : > "$T/busy"
    mkdir "$T/run/system-mirrors.lock"; echo 99999999 > "$T/run/system-mirrors.lock/pid"
    run system-mirrors detach; exits 0; members "$SSDS"
    [ ! -e "$T/run/system-mirrors.lock" ] || fail "lock was left behind"
    echo md9-id > "$T/ids/sda3"
    run system-mirrors detach --dry-run; exits 1; says 'sda has 2 partitions that belong to md9'
    for options in '' 'detach --hold' 'attach --unhold' 'other'; do run system-mirrors $options; exits 2; done
    uid=1000 run system-mirrors detach; exits 1; says 'sudo'
}
test_only_hdds_are_detached() {      # sdb turns out not to be an HDD after the checks have passed
    : > "$T/disk_changes"
    run system-mirrors detach; exits 1; says 'sdb1 is not on an HDD'; members 'dev-sdb1 dev-sdc1 dev-sdd1'
    ! grep -q -- '--fail sdb1\|--remove sdb1' "$T/calls" || fail "sdb1 was touched"
}
test_parallel_runs() {
    run system-mirrors detach; exits 0
    (run system-mirrors attach; exits 0; [ -z "$bad" ]) & sleep 1
    run system-mirrors detach; exits 0; says 'waiting for another run'
    wait $! || bad=1
    members "$SSDS"
}
test_swap() {
    run hdd-swap-off --dry-run; exits 0; unchanged; no_events
    says 'Memory: 16.0 GB, 8.0 GB available'; says 'Swap: 12.0 GB, 1.0 GB used'
    says '/dev/md256 (4.0 GB, 0.0 GB used) is on HDDs and would be turned off'; says 'would be left: 8.0 GB'
    run hdd-swap-off; exits 0; says 'Swap left: 8.0 GB'; event '4: [hdd-swap-off] HDD swap is turned off: /dev/md256. Memory: 16.0 GB'
    [ "$(cat "$T/calls")" = 'swapoff /dev/md256' ] || fail "calls: $(cat "$T/calls")"
    : > "$T/swap_refused"
    run hdd-swap-off; exits 1; says 'Swap left: 12.0 GB'; event '2: [hdd-swap-off] could not turn off HDD swap /dev/md256'
    run hdd-swap-off --other; exits 2
}
test_swap_kinds() {
    rm -r "$T/sys/block/md321"; mkdir "$T/sys/block/md256/slaves/sdc2"
    printf 'Filename Type Size Used Priority\n/dev/md256 partition 4194304 0 -3\n/dev/sda2 partition 1048576 0 -4\n/x/swap file 1048576 0 -5\n/dev/md999 partition 1048576 0 -6\n' > "$T/proc/swaps"
    run hdd-swap-off; exits 0; says 'md256 (4.0 GB, 0.0 GB used) is on HDDs and SSDs'; says 'is a file'; says 'disks are unknown'
    [ "$(cat "$T/calls")" = 'swapoff /dev/sda2' ] || fail "calls: $(cat "$T/calls")"
    printf 'Filename Type Size Used Priority\n/dev/sda2 partition 1048576 0 -4\n' > "$T/proc/swaps"
    run hdd-swap-off --dry-run; exits 0; says 'would be left: none'
    echo 4.5.4 > "$T/version"
    run hdd-swap-off; exits 1; says 'only QTS 5'
}
test_cache() {
    run cache-listings; exits 0; says 'files and folders listed'; no_events
    run cache-listings check; exits 0; says 'first time:  0.00 seconds'; says 'second time: 0.00'; says 'renew:       needed'; no_events; unchanged
    run cache-listings renew; exits 0; says 'last read times renewed'; event '4: [cache-listings] Last read'
    [ ! -e "$T/run/cache-listings.view" ] || fail "view was left behind"
    [ -e "$T/volume/a/b/file" ] || fail "a file is gone"
}
test_cache_renew_not_needed() {
    for option in noatime nodiratime,relatime; do
        echo "/dev/x $T/volume ext4 rw,$option 0 0" > "$T/proc/mounts"
        run cache-listings check; exits 0; says 'renew:       not needed'
        run cache-listings renew; exits 0; says 'renew is not needed'; no_events; unchanged
    done
    echo "/dev/x $T/volume ext4 rw 0 0" > "$T/proc/mounts"       # saves the time on every read
    for action in '' check; do run cache-listings $action; exits 1; says 'on every read'; no_events; done
    run cache-listings renew; exits 1; event '2: [cache-listings]'; unchanged
}
test_cache_problems() {
    : > "$T/old_python"
    run cache-listings renew; exits 1; says 'does not save the last read times'; event '2: [cache-listings]'
    [ ! -e "$T/run/cache-listings.view" ] || fail "view was left behind"
    rm "$T/old_python"; echo "CACHE_VOLUMES=\"/share/missing $T/volume\"" > "$T/settings.conf"
    run cache-listings renew; exits 1; says '/share/missing is not a mounted volume'; says 'last read times renewed'
    echo '/dev/y /share/CACHEDEV2_DATA ext4 rw 0 0' >> "$T/proc/mounts"; : > "$T/settings.conf"
    run cache-listings; exits 1; says 'CACHE_VOLUMES is not set'; says '  /share/CACHEDEV2_DATA'
    run cache-listings --dry-run; exits 2
}

[ $# -gt 0 ] || set -- $(declare -F | sed -n 's/^declare -f test_//p')
ROOT=$(mktemp -d); trap 'rm -rf "$ROOT"' EXIT
for name in "$@"; do
    ( T=$ROOT/$name; bad=''; mkdir "$T"; new_nas; "test_$name"; [ -z "$bad" ] && echo passed > "$T/passed" ) > "$ROOT/$name.out" 2>&1 &
done
wait
failed=0
for name in "$@"; do
    if [ -e "$ROOT/$name/passed" ]; then echo "ok      $name"; else echo "FAILED  $name"; failed=1; fi
    cat "$ROOT/$name.out"
done
exit $failed
