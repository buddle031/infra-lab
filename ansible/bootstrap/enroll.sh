#!/usr/bin/env bash
set -euo pipefail

key=$(cat "$1")
[[ $key =~ ^ssh-ed25519\ [a-zA-Z0-9+/=]+[[:space:]]infra-lab-ansible$ ]]
password_hash=$(tr -d '\r\n')
[[ $password_hash =~ ^\$6\$[a-zA-Z0-9./]+\$[a-zA-Z0-9./]+$ ]]
user=labadmin
directory=/home/labadmin/.ssh
getent passwd "$user" >/dev/null || useradd --create-home --shell /bin/bash "$user"
if [[ $(getent shadow "$user" | cut -d : -f 2) != "$password_hash" ]]; then
  printf '%s:%s\n' "$user" "$password_hash" | chpasswd -e
fi
install -d -m 0700 -o "$user" -g "$user" "$directory"

tmp=$(mktemp)
trap 'rm -f "$tmp"' EXIT
printf '%s\n' 'labadmin ALL=(root) PASSWD: ALL' >"$tmp"
visudo -cf "$tmp" >/dev/null
install -m 0440 "$tmp" /etc/sudoers.d/90-infra-lab

entry="from=\"192.168.77.13\",restrict $key"
if [[ -f "$directory/authorized_keys" ]]; then
  sed '/ infra-lab-ansible$/d' "$directory/authorized_keys" >"$tmp"
else
  : >"$tmp"
fi
printf '%s\n' "$entry" >>"$tmp"
install -m 0600 -o "$user" -g "$user" "$tmp" "$directory/authorized_keys"
restorecon -RF "$directory"
