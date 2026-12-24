#!/usr/bin/env bash
set -euo pipefail

address=$1
device=eth1
profile=infra-lab-internal
case "$address" in
  192.168.77.11|192.168.77.12|192.168.77.13) ;;
  *) echo "Unexpected lab address: $address" >&2; exit 1 ;;
esac

ip link show dev "$device" >/dev/null
if ip -4 route show default dev "$device" | grep -q .; then
  echo "Refusing to change the default-route interface" >&2
  exit 1
fi

changed=0
if ! nmcli -g NAME connection show | grep -Fxq "$profile"; then
  nmcli connection add type ethernet ifname "$device" con-name "$profile" \
    connection.autoconnect yes connection.autoconnect-priority 100 \
    connection.zone public ipv4.method manual ipv4.addresses "$address/24" \
    ipv4.never-default yes ipv6.method disabled
  changed=1
fi

settings=(
  connection.interface-name "$device"
  connection.autoconnect yes
  connection.autoconnect-priority 100
  connection.zone public
  ipv4.method manual
  ipv4.addresses "$address/24"
  ipv4.gateway ""
  ipv4.dns ""
  ipv4.never-default yes
  ipv6.method disabled
)
for ((index=0; index < ${#settings[@]}; index+=2)); do
  if [[ $(nmcli -g "${settings[index]}" connection show "$profile") != "${settings[index+1]}" ]]; then
    nmcli connection modify "$profile" "${settings[@]}"
    changed=1
    break
  fi
done

if ((changed)) || [[ $(nmcli -g GENERAL.CONNECTION device show "$device") != "$profile" ]] ||
   ! ip -4 -o addr show dev "$device" | grep -Fq " $address/24 "; then
  nmcli --wait 15 connection up "$profile" ifname "$device"
  changed=1
fi
printf 'network_changed=%s\n' "$changed"
