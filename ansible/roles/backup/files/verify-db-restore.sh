#!/usr/bin/env bash
set -euo pipefail

[[ $(hostname -f) == lab-db.lab.test && $EUID == 0 && $# == 2 ]]
bundle=$1
id=$2
[[ $id =~ ^[a-z0-9-]{1,40}$ ]]
cd "$bundle"
[[ $(wc -l < SHA256SUMS) == 1 ]]
grep -qxE '[0-9a-f]{64}  infra_lab[.]sql[.]gz' SHA256SUMS
sha256sum -c --strict SHA256SUMS
gzip -t infra_lab.sql.gz

sql() {
    mariadb --batch --skip-column-names "$1" -e "$2"
}

row_count() {
    sql "$1" 'SELECT COUNT(*) FROM probes'
}

row_digest() {
    sql "$1" 'SELECT id FROM probes ORDER BY BINARY id' | sha256sum | cut -d ' ' -f 1
}

target=infra_lab_restore_$(date -u +%Y%m%d_%H%M%S)
source_count=$(row_count infra_lab)
source_digest=$(row_digest infra_lab)
[[ $(sql infra_lab "SELECT id FROM probes WHERE id='$id'") == "$id" ]]

mariadb --batch -e "CREATE DATABASE $target"
empty=$(sql "$target" "SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA='$target'")
[[ $empty == 0 ]]
printf 'restore_target=%s tables_before=%s\n' "$target" "$empty"

gzip -dc infra_lab.sql.gz | mariadb --batch "$target"
restored_count=$(row_count "$target")
restored_digest=$(row_digest "$target")
restored_id=$(sql "$target" "SELECT id FROM probes WHERE id='$id'")
printf 'source_rows=%s restored_rows=%s\n' "$source_count" "$restored_count"
printf 'source_sha256=%s restored_sha256=%s\n' "$source_digest" "$restored_digest"
printf 'restored_probe=%s\n' "$restored_id"
[[ $source_count == "$restored_count" && $source_digest == "$restored_digest" && $restored_id == "$id" ]]
