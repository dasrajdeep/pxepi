#!/bin/bash

set -euo pipefail

IFACE="${1:-eno1}"
SERVER_CIDR="${2:-192.168.2.10/24}"

ensure_ip() {
	sudo ip link set "$IFACE" up
	# replace is idempotent and restores address after link flaps
	sudo ip addr replace "$SERVER_CIDR" dev "$IFACE"
}

if ! ip link show "$IFACE" >/dev/null 2>&1; then
	echo "Interface $IFACE does not exist."
	exit 1
fi

echo "Ensuring $IFACE has static address $SERVER_CIDR ..."
ensure_ip

# Link can flap during Pi netboot and temporarily drop interface settings.
# Keep re-applying interface state/address while DHCP is running.
(
	while true; do
		ensure_ip >/dev/null 2>&1 || true
		sleep 2
	done
) &
KEEP_IP_PID=$!

cleanup() {
	kill "$KEEP_IP_PID" >/dev/null 2>&1 || true
}
trap cleanup EXIT

sudo docker run -it --rm --init --net host \
	-v "$(pwd)/data":/data \
	-v "$(pwd)/tftp":/srv/tftp \
	networkboot/dhcpd:1.3.0 "$IFACE"
