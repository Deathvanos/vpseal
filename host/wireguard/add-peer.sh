#!/usr/bin/env bash
# Adds a VPN device and prints its config (text + QR code for the WireGuard phone app).
#
#   sudo /srv/vpseal/host/wireguard/add-peer.sh <name>       e.g. pc, phone
#   sudo /srv/vpseal/host/wireguard/add-peer.sh --remove <name>
#
# The client config is also saved in /etc/wireguard/clients/<name>.conf (root only).
# Import it in the WireGuard app (Windows: "Import tunnel from file", phone: scan the QR code),
# then delete any copy you made outside the device.
set -euo pipefail

WG=/etc/wireguard
NET=10.8.0
PORT=51820
[[ $EUID -eq 0 ]] || { echo "Run with sudo." >&2; exit 1; }
[[ -f "$WG/wg0.conf" ]] || { echo "Run setup.sh first." >&2; exit 1; }

if [[ "${1:-}" == "--remove" ]]; then
    name=${2:?name}
    pub=$(sed -n 's/^PrivateKey = //p' "$WG/clients/$name.conf" | wg pubkey)
    # remove the block from "# peer: <name>" to its AllowedIPs line
    sed -i "/^# peer: $name\$/,/^AllowedIPs/d" "$WG/wg0.conf"
    wg set wg0 peer "$pub" remove
    rm -f "$WG/clients/$name.conf"
    echo "Removed $name"; exit 0
fi

name=${1:?usage: add-peer.sh <name>}
[[ "$name" =~ ^[a-z0-9-]+$ ]] || { echo "Name: lowercase letters, digits, dashes" >&2; exit 1; }
[[ -f "$WG/clients/$name.conf" ]] && { echo "$name already exists ($WG/clients/$name.conf)" >&2; exit 1; }

last=$(grep -oP "^AllowedIPs = ${NET//./\\.}\.\K[0-9]+" "$WG/wg0.conf" | sort -n | tail -1 || true)
ip=$(( ${last:-1} + 1 ))
(( ip < 255 )) || { echo "No free address" >&2; exit 1; }

umask 077
priv=$(wg genkey); pub=$(echo "$priv" | wg pubkey); psk=$(wg genpsk)
server_pub=$(cat "$WG/server.pub")
iface=$(ip route show default | awk '{print $5; exit}')
# Public IP of the server (override with ENDPOINT=1.2.3.4 if the server is behind NAT)
endpoint=${ENDPOINT:-$(ip -4 addr show "$iface" | awk '/inet /{sub(/\/.*/,"",$2); print $2; exit}')}

printf '\n# peer: %s\n[Peer]\nPublicKey = %s\nPresharedKey = %s\nAllowedIPs = %s.%s/32\n' \
    "$name" "$pub" "$psk" "$NET" "$ip" >> "$WG/wg0.conf"
wg syncconf wg0 <(wg-quick strip wg0)

cat > "$WG/clients/$name.conf" <<EOF
[Interface]
PrivateKey = $priv
Address = $NET.$ip/32
DNS = $NET.1

[Peer]
PublicKey = $server_pub
PresharedKey = $psk
Endpoint = $endpoint:$PORT
AllowedIPs = $NET.0/24
PersistentKeepalive = 25
EOF

echo "==> $name = $NET.$ip  ($WG/clients/$name.conf)"
cat "$WG/clients/$name.conf"
qrencode -t ansiutf8 < "$WG/clients/$name.conf"
