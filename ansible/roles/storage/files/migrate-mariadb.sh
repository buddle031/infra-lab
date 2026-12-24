#!/usr/bin/env bash
set -euo pipefail

[[ $EUID == 0 && $(hostname -f) == lab-db.lab.test ]]
exec 9>/run/lock/infra-lab-raid.lock
flock -x 9

mount_point=/srv/infra-lab
source_dir=/var/lib/mysql
data_dir=$mount_point/mysql
override_dir=/etc/systemd/system/mariadb.service.d
override=$override_dir/infra-lab-storage.conf
entry="$data_dir $source_dir none bind,x-systemd.requires-mounts-for=$mount_point 0 0"
volume=$(lsblk -dnro MAJ:MIN /dev/infra_lab_vg/data)
[[ $(findmnt -nr -o MAJ:MIN --mountpoint "$mount_point") == "$volume" ]]

verify_mount() {
    [[ $(findmnt -nr -o MAJ:MIN --mountpoint "$source_dir") == "$volume" &&
       $(findmnt -nr -o FSROOT --mountpoint "$source_dir") == /mysql ]]
}

if mountpoint -q "$source_dir"; then
    verify_mount
    grep -Fxq "$entry" /etc/fstab
    grep -Fxq "RequiresMountsFor=$source_dir" "$override"
    printf 'mariadb_storage_changed=0\n'
    exit 0
fi

[[ ! -e $data_dir && ! -e $override && ! -L $source_dir && -d $source_dir ]]
if findmnt --fstab --mountpoint "$source_dir" >/dev/null; then
    echo 'MariaDB already has a persistent mount entry.' >&2
    exit 1
fi

row_hash() {
    mariadb --batch --skip-column-names -e 'SELECT id FROM infra_lab.probes ORDER BY id' | sha256sum | cut -d ' ' -f 1
}

expected_hash=$(row_hash)
fstab_before=$(mktemp)
cp --preserve=mode,ownership /etc/fstab "$fstab_before"
staging=$(mktemp -d "$mount_point/.mysql-migration.XXXXXX")
finished=0

restore() {
    if (( !finished )); then
        systemctl stop mariadb || true
        if verify_mount; then umount "$source_dir" || return 1; fi
        if [[ -d $data_dir && ! -e $staging ]]; then mv -T -- "$data_dir" "$staging"; fi
        cp --preserve=mode,ownership "$fstab_before" /etc/fstab
        if [[ -e $override ]]; then rm -- "$override"; fi
        systemctl daemon-reload
        systemctl start mariadb
    fi
    rm -- "$fstab_before"
}
trap restore EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP

systemctl stop mariadb
rsync -aHAX "$source_dir/" "$staging/"
mv -T -- "$staging" "$data_dir"
printf '\n%s\n' "$entry" >> /etc/fstab
install -d -m 0755 "$override_dir"
printf '[Unit]\nRequiresMountsFor=%s\n' "$source_dir" > "$override"
systemctl daemon-reload
mount "$source_dir"
verify_mount
restorecon -RF "$source_dir"
systemctl start mariadb
[[ $(row_hash) == "$expected_hash" ]]
finished=1
printf 'mariadb_storage_changed=1\nprobe_rows_sha256=%s\n' "$expected_hash"
