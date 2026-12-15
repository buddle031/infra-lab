#!/usr/bin/env bash
set -euo pipefail
umask 077

role=$(hostname -s)
src=$(dirname "$(readlink -f "$0")")
if (( EUID != 0 )) || [[ $role != lab-web && $role != lab-db ]]; then
    echo 'Run as root on lab-web or lab-db.' >&2
    exit 1
fi

[[ $(getenforce) == Enforcing ]]
systemctl is-active --quiet firewalld
systemctl is-active --quiet sshd
[[ $(firewall-cmd --get-zone-of-interface=enp0s8) == public ]]

# Read from a local terminal. The credential never enters command arguments or shell history.
IFS= read -rs -p 'Lab application credential input: ' db_pass </dev/tty
printf '\n'
if [[ ! $db_pass =~ ^[A-Za-z0-9-]{24,64}$ ]]; then
    echo 'Unexpected credential format.' >&2
    exit 1
fi

allow_service() {
    local peer=$1 address=$2 port=$3 service=$4
    local rule="rule family=\"ipv4\" source address=\"$peer/32\" destination address=\"$address/32\" port port=\"$port\" protocol=\"tcp\" accept"
    for mode in runtime permanent; do
        local options=(--zone=public)
        [[ $mode != permanent ]] || options+=(--permanent)
        if firewall-cmd "${options[@]}" --query-service="$service" >/dev/null ||
           firewall-cmd "${options[@]}" --query-port="$port/tcp" >/dev/null; then
            echo "Existing broad allow rule for $port/tcp. Review before continuing." >&2
            exit 1
        fi
        firewall-cmd "${options[@]}" --add-rich-rule="$rule"
    done
}

wait_for_network() {
    install -d -m 0755 "/etc/systemd/system/$1.service.d"
    install -m 0644 "$src/network-online.conf" "/etc/systemd/system/$1.service.d/infra-lab.conf"
    restorecon -R "/etc/systemd/system/$1.service.d"
    systemctl daemon-reload
}

if [[ $role == lab-db ]]; then
    ip -o -4 addr show dev enp0s8 | grep -Fq '192.168.77.12/24'
    install -m 0644 "$src/mariadb.cnf" /etc/my.cnf.d/90-infra-lab.cnf
    restorecon /etc/my.cnf.d/90-infra-lab.cnf
    wait_for_network mariadb
    allow_service 192.168.77.11 192.168.77.12 3306 mysql
    systemctl enable --now mariadb

    # The MariaDB native password verifier lets provisioning send SQL without plaintext.
    if [[ $(mariadb --batch --skip-column-names -e 'SELECT @@GLOBAL.general_log') != 0 ]]; then
        echo 'MariaDB general logging is enabled. Review before provisioning.' >&2
        exit 1
    fi
    verifier=$(printf '%s' "$db_pass" | openssl dgst -sha1 -binary |
        openssl dgst -sha1 -r | awk '{print "*" toupper($1)}')
    unset db_pass

    # Skip the authentication clause in any SQL error output.
    if ! mariadb --batch >/dev/null 2>&1 <<SQL
CREATE DATABASE IF NOT EXISTS infra_lab;
CREATE TABLE IF NOT EXISTS infra_lab.probes (
    id VARCHAR(40) CHARACTER SET ascii NOT NULL PRIMARY KEY
) ENGINE=InnoDB;
CREATE USER IF NOT EXISTS 'infra_probe'@'192.168.77.11' IDENTIFIED BY PASSWORD '$verifier';
ALTER USER 'infra_probe'@'192.168.77.11' IDENTIFIED BY PASSWORD '$verifier';
GRANT SELECT, INSERT ON infra_lab.probes TO 'infra_probe'@'192.168.77.11';
SQL
    then
        echo 'Schema or account provisioning failed.' >&2
        exit 1
    fi
    unset verifier
    mariadb --batch --skip-column-names <<'SQL'
SELECT User, Host FROM mysql.user WHERE User = 'infra_probe';
SELECT PRIVILEGE_TYPE, TABLE_SCHEMA, TABLE_NAME, IS_GRANTABLE
  FROM information_schema.TABLE_PRIVILEGES
 WHERE GRANTEE = CONCAT(QUOTE('infra_probe'), '@', QUOTE('192.168.77.11'))
 ORDER BY PRIVILEGE_TYPE;
SQL
else
    ip -o -4 addr show dev enp0s8 | grep -Fq '192.168.77.11/24'
    driver=$(rpm -ql mariadb-java-client | awk '/\/mariadb-java-client[^/]*\.jar$/ { print; exit }')
    test -r "$driver"

    # Preserve the distro templates once and use their original systemd units.
    cp --no-clobber /etc/nginx/nginx.conf /etc/nginx/nginx.conf.pre-infra-lab
    cp --no-clobber /etc/tomcat/server.xml /etc/tomcat/server.xml.pre-infra-lab
    install -m 0644 "$src/nginx.conf" /etc/nginx/nginx.conf
    install -m 0644 "$src/server.xml" /etc/tomcat/server.xml

    app=/var/lib/tomcat/webapps/lab
    install -d -m 0755 "$app/WEB-INF/lib"
    install -m 0644 "$src/probe.jsp" "$app/probe.jsp"
    install -m 0644 "$driver" "$app/WEB-INF/lib/mariadb-java-client.jar"
    tmp=$(mktemp /etc/tomcat/.infra-lab.XXXXXX)
    trap 'rm -f -- "$tmp"' EXIT
    printf 'password=%s\n' "$db_pass" >"$tmp"
    unset db_pass
    chgrp tomcat "$tmp"
    chmod 0640 "$tmp"
    mv -f -- "$tmp" /etc/tomcat/infra-lab.properties
    trap - EXIT

    restorecon -R "$app"
    restorecon /etc/nginx/nginx.conf /etc/tomcat/server.xml /etc/tomcat/infra-lab.properties
    wait_for_network nginx
    allow_service 192.168.77.13 192.168.77.11 80 http
    setsebool -P httpd_can_network_relay on
    nginx -t
    systemctl enable --now tomcat nginx
fi

echo "CONFIGURATION_OK $role"
