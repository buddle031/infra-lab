#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C

if (( EUID != 0 )) || [[ $(hostname -s) != lab-web ]]; then
    echo 'Run as root on lab-web only. This interrupts the lab Tomcat service.' >&2
    exit 1
fi

id=${1:-baseline-20261216}
[[ $id =~ ^[a-z0-9-]{1,40}$ ]]
hold_seconds=${2:-0}
[[ $hold_seconds =~ ^([0-9]|[1-8][0-9]|90)$ ]]
proxy_root=http://192.168.77.11/
proxy="${proxy_root}lab/probe.jsp?id=$id"
direct="http://127.0.0.1:8080/lab/probe.jsp?id=$id"

status() {
    curl -sS --noproxy '*' --max-time 8 -o /dev/null -w '%{http_code}' "$1"
}

observe() {
    local label=$1 expected_static=$2 expected_proxy=$3
    local static_code proxy_code
    static_code=$(status "$proxy_root")
    proxy_code=$(status "$proxy")
    printf '%s static=%s proxy=%s\n' "$label" "$static_code" "$proxy_code"
    [[ $static_code == "$expected_static" && $proxy_code == "$expected_proxy" ]]
}

systemctl is-active --quiet nginx
systemctl is-active --quiet tomcat
observe before 200 200
listeners=$(ss -H -lnt 'sport = :8080')
[[ $listeners == *127.0.0.1* ]]
printf 'before listener=%s\n' "$listeners"
[[ $(curl -fsS --noproxy '*' --max-time 8 "$direct") == "found $id" ]]
cursor=$(journalctl -u tomcat -n 1 --show-cursor --no-pager | sed -n 's/^-- cursor: //p')
[[ -n $cursor ]]
log_lines=$(wc -l </var/log/nginx/error.log)

# Restore the previously running service when a later check fails or the shell is interrupted.
restore_needed=1
restore() {
    if (( restore_needed )); then
        systemctl start tomcat || echo 'Tomcat restore failed. Run systemctl start tomcat on lab-web.' >&2
    fi
}
trap restore EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP

systemctl stop tomcat
state=$(systemctl is-active tomcat || :)
printf 'during tomcat=%s\n' "$state"
[[ $state == inactive && -z $(ss -H -lnt 'sport = :8080') ]]
echo 'during listener=absent'
direct_rc=0
status "$direct" >/dev/null 2>&1 || direct_rc=$?
printf 'during direct_curl_exit=%s\n' "$direct_rc"
[[ $direct_rc == 7 ]]
observe during 200 502
tail -n "+$((log_lines + 1))" /var/log/nginx/error.log |
    grep -F "GET /lab/probe.jsp?id=$id " |
    grep -F '127.0.0.1:8080' |
    grep -oF '111: Connection refused'

sleep "$hold_seconds"
systemctl start tomcat
for attempt in {1..15}; do
    if body=$(curl -fsS --noproxy '*' --max-time 3 "$proxy" 2>/dev/null) &&
       [[ $body == "found $id" ]]; then
        break
    fi
    sleep 2
done
[[ $body == "found $id" ]]
systemctl is-active --quiet nginx
systemctl is-active --quiet tomcat
listeners=$(ss -H -lnt 'sport = :8080')
[[ $listeners == *127.0.0.1* ]]
printf 'after listener=%s\n' "$listeners"
observe after 200 200
printf 'after body=%s\n' "$body"
restore_needed=0
journalctl -u tomcat --after-cursor "$cursor" --no-pager -o cat |
    grep -E 'Stopping Apache Tomcat|Stopped Apache Tomcat|Starting Apache Tomcat|Started Apache Tomcat' ||
    echo 'Review the Tomcat unit journal for lifecycle messages.'
