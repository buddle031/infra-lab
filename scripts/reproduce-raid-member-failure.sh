#!/usr/bin/env bash
set -euo pipefail

[[ $(hostname -f) == lab-db.lab.test && $EUID == 0 && $# == 2 ]]
exec 9>/run/lock/infra-lab-raid.lock
flock -x 9
array=/dev/md/infra-lab
member_id=$1
probe_id=$2
[[ $member_id =~ ^/dev/disk/by-id/ata-VBOX_HARDDISK_VB[[:xdigit:]]{8}-[[:xdigit:]]{8}$ ]]
[[ $probe_id =~ ^[a-z0-9-]{1,40}$ ]]
member=$(readlink -e "$member_id")
md_sys=/sys/class/block/$(basename "$(readlink -e "$array")")/md
[[ -e $md_sys/../slaves/${member##*/} && $(cat "$md_sys/level") == raid1 ]]
[[ $(cat "$md_sys/raid_disks") == 2 && $(cat "$md_sys/degraded") == 0 ]]
[[ $(cat "$md_sys/sync_action") == idle ]]
storage=/srv/infra-lab
[[ $(findmnt -n -o FSTYPE --mountpoint "$storage") == xfs ]]
[[ $(findmnt -nr -o MAJ:MIN --mountpoint "$storage") == "$(lsblk -dnro MAJ:MIN /dev/infra_lab_vg/data)" ]]

probe=$(mktemp --tmpdir="$storage" .raid-probe.XXXXXX)
dd if=/dev/urandom of="$probe" bs=1M count=1 conv=fsync status=none
baseline=$(sha256sum "$probe" | cut -d ' ' -f 1)

observe() {
    local phase=$1 expected_degraded=$2 row hash
    row=$(mariadb --batch --skip-column-names -e "SELECT id FROM infra_lab.probes WHERE id='$probe_id'")
    hash=$(sha256sum "$probe" | cut -d ' ' -f 1)
    [[ $row == "$probe_id" && $hash == "$baseline" && $(cat "$md_sys/degraded") == "$expected_degraded" ]]
    printf '%s degraded=%s sync=%s probe=%s sha256=%s\n' \
        "$phase" "$expected_degraded" "$(cat "$md_sys/sync_action")" "$row" "$hash"
}

restore=0
repair() {
    if ((restore)); then
        if [[ -r $md_sys/dev-${member##*/}/state ]] &&
           grep -qw faulty "$md_sys/dev-${member##*/}/state"; then
            mdadm --manage "$array" --remove "$member"
        fi
        if [[ ! -e $md_sys/../slaves/${member##*/} ]]; then
            mdadm --manage "$array" --re-add "$member" || mdadm --manage "$array" --add "$member"
        fi
    fi
}
trap repair EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP

observe before 0
restore=1
mdadm --manage "$array" --fail "$member"
mdadm --manage "$array" --remove "$member"
observe during 1
repair
for ((attempt=0; attempt<120; attempt++)); do
    if [[ $(cat "$md_sys/degraded") == 0 && $(cat "$md_sys/sync_action") == idle ]]; then
        break
    fi
    sleep 5
done
[[ $(cat "$md_sys/sync_action") == idle ]]
observe after 0
restore=0
