#!/usr/bin/env bash
set -euo pipefail

# Enable internet sharing from host uplink (default route iface) to Pi link iface.
# Usage: ./enable_pi_internet.sh [PI_IFACE]
# Example: ./enable_pi_internet.sh eno1

PI_IFACE="${1:-eno1}"
UPLINK_IFACE="$(ip -4 route | awk '/^default/ {print $5; exit}')"

if [[ -z "$UPLINK_IFACE" ]]; then
  echo "Could not detect uplink interface from default route."
  exit 1
fi

if [[ "$UPLINK_IFACE" == "$PI_IFACE" ]]; then
  echo "Uplink interface and Pi interface are the same: $PI_IFACE"
  exit 1
fi

echo "Enabling IPv4 forwarding..."
sudo sysctl -w net.ipv4.ip_forward=1 >/dev/null

# Persist forwarding across reboot.
if ! grep -q '^net.ipv4.ip_forward=1$' /etc/sysctl.conf; then
  echo 'net.ipv4.ip_forward=1' | sudo tee -a /etc/sysctl.conf >/dev/null
fi

echo "Configuring NAT: $PI_IFACE -> $UPLINK_IFACE"

# NAT Pi subnet out through uplink.
sudo iptables -t nat -C POSTROUTING -s 192.168.2.0/24 -o "$UPLINK_IFACE" -j MASQUERADE 2>/dev/null || \
  sudo iptables -t nat -A POSTROUTING -s 192.168.2.0/24 -o "$UPLINK_IFACE" -j MASQUERADE

# Allow forwarding both directions for related traffic.
sudo iptables -C FORWARD -i "$PI_IFACE" -o "$UPLINK_IFACE" -j ACCEPT 2>/dev/null || \
  sudo iptables -A FORWARD -i "$PI_IFACE" -o "$UPLINK_IFACE" -j ACCEPT

sudo iptables -C FORWARD -i "$UPLINK_IFACE" -o "$PI_IFACE" -m state --state RELATED,ESTABLISHED -j ACCEPT 2>/dev/null || \
  sudo iptables -A FORWARD -i "$UPLINK_IFACE" -o "$PI_IFACE" -m state --state RELATED,ESTABLISHED -j ACCEPT

echo "Done."
echo "Uplink: $UPLINK_IFACE"
echo "Pi iface: $PI_IFACE"
echo "If DHCP is already running, restart it so clients receive updated gateway (192.168.2.10)."
