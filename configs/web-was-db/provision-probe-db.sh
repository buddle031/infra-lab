#!/usr/bin/env bash
set -euo pipefail

IFS= read -r password
[[ $password =~ ^[A-Za-z0-9-]{24,64}$ ]]

query() {
    printf '%s\n' "$1" | mariadb --batch --skip-column-names
}

if [[ $(query 'SELECT @@GLOBAL.general_log') != 0 ]]; then
    echo 'MariaDB general logging must be off during account provisioning.' >&2
    exit 1
fi

account="'infra_probe'@'192.168.77.11'"
grantee="CONCAT(QUOTE('infra_probe'), '@', QUOTE('192.168.77.11'))"
changed=0

if [[ $(query "SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA='infra_lab' AND TABLE_NAME='probes'") == 0 ]]; then
    query 'CREATE DATABASE IF NOT EXISTS infra_lab;
           CREATE TABLE IF NOT EXISTS infra_lab.probes (
               id VARCHAR(40) CHARACTER SET ascii NOT NULL PRIMARY KEY
           ) ENGINE=InnoDB;'
    changed=1
fi

# MariaDB 10.5 native password verifier. Provisioning never sends the cleartext password to SQL.
verifier=$(printf '%s' "$password" | openssl dgst -sha1 -binary |
    openssl dgst -sha1 -r | awk '{print "*" toupper($1)}')
unset password
account_filter="User='infra_probe' AND Host='192.168.77.11'"
if [[ $(query "SELECT COUNT(*) FROM mysql.user WHERE $account_filter AND plugin='mysql_native_password' AND authentication_string='$verifier'" 2>/dev/null) != 1 ]]; then
    if ! query "CREATE USER IF NOT EXISTS $account IDENTIFIED BY PASSWORD '$verifier';
                ALTER USER $account IDENTIFIED BY PASSWORD '$verifier';" >/dev/null 2>&1; then
        echo 'MariaDB application account provisioning failed.' >&2
        exit 1
    fi
    changed=1
fi
unset verifier

expected_grants="GRANTEE=$grantee AND TABLE_SCHEMA='infra_lab' AND TABLE_NAME='probes'"
grants=$(query "SELECT PRIVILEGE_TYPE FROM information_schema.TABLE_PRIVILEGES
                WHERE $expected_grants AND IS_GRANTABLE='NO' ORDER BY PRIVILEGE_TYPE")
if [[ $grants != $'INSERT\nSELECT' ]]; then
    query "GRANT SELECT, INSERT ON infra_lab.probes TO $account"
    changed=1
fi

extras=$(query "SELECT (SELECT COUNT(*) FROM information_schema.USER_PRIVILEGES WHERE GRANTEE=$grantee AND (PRIVILEGE_TYPE<>'USAGE' OR IS_GRANTABLE<>'NO'))
                     + (SELECT COUNT(*) FROM information_schema.SCHEMA_PRIVILEGES WHERE GRANTEE=$grantee)
                     + (SELECT COUNT(*) FROM information_schema.COLUMN_PRIVILEGES WHERE GRANTEE=$grantee)
                     + (SELECT COUNT(*) FROM information_schema.TABLE_PRIVILEGES WHERE GRANTEE=$grantee AND NOT
                        (TABLE_SCHEMA='infra_lab' AND TABLE_NAME='probes' AND IS_GRANTABLE='NO' AND PRIVILEGE_TYPE IN ('SELECT', 'INSERT')))
                     + (SELECT COUNT(*) FROM mysql.roles_mapping WHERE User='infra_probe' AND Host='192.168.77.11')")
if [[ $extras != 0 ]]; then
    echo 'Additional MariaDB application privileges require review.' >&2
    exit 1
fi

query "SELECT User, Host FROM mysql.user WHERE $account_filter;
       SELECT PRIVILEGE_TYPE, TABLE_SCHEMA, TABLE_NAME, IS_GRANTABLE
       FROM information_schema.TABLE_PRIVILEGES WHERE $expected_grants ORDER BY PRIVILEGE_TYPE;"
printf 'probe_db_changed=%s\n' "$changed"
