#!/usr/bin/env bash
set -euo pipefail

# Convenience wrapper: download Ubuntu Pi OS image + Pi firmware payload.
# Usage:
#   ./download_images.sh [pi_serial] [firmware_tag]
# Examples:
#   ./download_images.sh
#   ./download_images.sh 51917fb7 master

PI_SERIAL="${1:-}"
FIRMWARE_TAG="${2:-master}"

cd "$(dirname "$0")"

./download_ubuntu_pi_image.sh

if [[ -n "$PI_SERIAL" ]]; then
  ./download_pi4_tftp.sh "$FIRMWARE_TAG" "$PI_SERIAL"
else
  ./download_pi4_tftp.sh "$FIRMWARE_TAG"
fi

echo "All image downloads completed."
