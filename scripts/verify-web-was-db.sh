#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C

if [[ $(hostname -s) != lab-mgmt ]]; then
    echo 'Run on lab-mgmt.' >&2
    exit 1
fi

mode=${1:-access}
id=${2:-baseline-20261216}
if [[ ! $id =~ ^[a-z0-9-]{1,40}$ ]]; then
    echo 'Invalid synthetic probe ID.' >&2
    exit 1
fi

source_ip=192.168.77.13
web=192.168.77.11
db=192.168.77.12
url="http://$web/lab/probe.jsp?id=$id"
tmp=$(mktemp -d)
trap 'rm -f "$tmp/headers" "$tmp/body"; rmdir "$tmp"' EXIT

http() {
    local method=$1 target=$2 expected_status=$3 expected_body=$4
    local status
    status=$(curl -sS --noproxy '*' --interface "$source_ip" --max-time 12 \
        -X "$method" -D "$tmp/headers" -o "$tmp/body" -w '%{http_code}' "$target")
    printf 'HTTP %s %s -> %s\n' "$method" "$target" "$status"
    [[ $status == "$expected_status" && $(cat "$tmp/body") == "$expected_body" ]]
    if [[ $target == "$url" ]]; then
        grep -qi '^X-Lab-Backend: tomcat' "$tmp/headers"
        printf 'backend=tomcat body=%s\n' "$expected_body"
    fi
}

blocked() {
    local host=$1 port=$2 status=0 reason
    timeout 4 bash -c 'exec 3<>/dev/tcp/$1/$2' _ "$host" "$port" 2>"$tmp/body" || status=$?
    case "$status" in
        1) reason=$(grep -Eo 'No route to host|Connection refused|Connection timed out' "$tmp/body" | head -n 1) ;;
        124) reason='Timed out' ;;
        *) printf 'Unexpected TCP result for %s:%s (exit %s)\n' "$host" "$port" "$status" >&2; return 1 ;;
    esac
    printf 'TCP %s:%s blocked (exit %s, %s)\n' "$host" "$port" "$status" "$reason"
}

case "$mode" in
    access)
        for host in "$web" "$db"; do
            route=$(ip -4 route get "$host")
            [[ $route == *"src $source_ip"* ]]
            printf '%s\n' "${route%%$'\n'*}"
            ping -q -c 1 -W 2 "$host" | grep 'packets transmitted'
        done
        http GET "http://$web/" 200 'infra-lab nginx'
        blocked "$web" 8080
        blocked "$db" 3306
        ;;
    roundtrip)
        http POST "$url" 201 "saved $id"
        http GET "$url" 200 "found $id"
        ;;
    read)
        http GET "$url" 200 "found $id"
        ;;
    *)
        echo 'Usage: verify-web-was-db.sh {access|roundtrip|read} [probe-id]' >&2
        exit 2
        ;;
esac
