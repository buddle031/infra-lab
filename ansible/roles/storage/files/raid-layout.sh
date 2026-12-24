#!/usr/bin/env bash
set -euo pipefail

array=/dev/md/infra-lab
vg=infra_lab_vg
lv=/dev/$vg/data
expected_size=8589934592
changed=0

[[ $(hostname -f) == lab-db.lab.test && $# == 2 && $1 != "$2" ]]
exec 9>/run/lock/infra-lab-raid.lock
flock -x 9
root_device=$(findmnt -n -o SOURCE --mountpoint /)
root_ancestors=$(lsblk -snrpo NAME "$root_device")
members=()
for id in "$@"; do
    [[ $id =~ ^/dev/disk/by-id/ata-VBOX_HARDDISK_VB[[:xdigit:]]{8}-[[:xdigit:]]{8}$ ]]
    device=$(readlink -e "$id")
    [[ -b $device && $(lsblk -dnro TYPE "$device") == disk ]]
    [[ $(blockdev --getsize64 "$device") == "$expected_size" ]]
    if grep -Fxq "$device" <<< "$root_ancestors"; then
        echo 'An approved identifier points to an OS disk.' >&2
        exit 1
    fi
    members+=("$device")
done
[[ ${members[0]} != "${members[1]}" ]]

if [[ ! -b $array ]]; then
    for device in "${members[@]}"; do
        [[ $(lsblk -nro TYPE "$device") == disk && -z $(wipefs --no-act --noheadings "$device") ]]
    done
    mdadm --create "$array" --run --name=infra-lab --homehost=any --metadata=1.2 \
        --level=1 --raid-devices=2 --bitmap=internal "${members[@]}"
    udevadm settle
    changed=1
fi

md_device=$(basename "$(readlink -e "$array")")
md_sys=/sys/class/block/$md_device
array_state=$(mdadm --detail --export "$array")
grep -Fxq 'MD_LEVEL=raid1' <<< "$array_state"
grep -Fxq 'MD_DEVICES=2' <<< "$array_state"
[[ $(cat "$md_sys/md/degraded") == 0 ]]
expected_members=$(printf '%s\n' "${members[@]##*/}" | sort)
actual_members=$(ls -1 "$md_sys/slaves" | sort)
[[ $actual_members == "$expected_members" ]]

if ! pvs --noheadings "$array" 9>&- >/dev/null 2>&1; then
    [[ -z $(wipefs --no-act --noheadings "$array") ]]
    pvcreate "$array" 9>&-
    changed=1
fi

vg_for_array=$(pvs --noheadings -o vg_name "$array" 9>&- | xargs)
if [[ -z $vg_for_array ]]; then
    if vgs "$vg" 9>&- >/dev/null 2>&1; then
        echo 'The lab volume-group name already exists on different storage.' >&2
        exit 1
    fi
    vgcreate "$vg" "$array" 9>&-
    changed=1
else
    [[ $vg_for_array == "$vg" ]]
fi
[[ $(vgs --noheadings -o pv_count "$vg" 9>&- | xargs) == 1 ]]

if ! lvs "$lv" 9>&- >/dev/null 2>&1; then
    lvcreate -l 80%FREE -n data "$vg" 9>&-
    changed=1
fi

signatures=$(wipefs --no-act --noheadings --output TYPE "$lv")
case "$signatures" in
    '') mkfs.xfs "$lv"; changed=1 ;;
    xfs) ;;
    *) echo 'The lab logical volume already contains an unexpected signature.' >&2; exit 1 ;;
esac

printf 'md_uuid=%s\n' "$(sed -n 's/^MD_UUID=//p' <<< "$array_state")"
printf 'fs_uuid=%s\n' "$(blkid -s UUID -o value "$lv")"
printf 'storage_changed=%s\n' "$changed"
