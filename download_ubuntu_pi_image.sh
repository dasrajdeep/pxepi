#!/usr/bin/env bash
set -euo pipefail

# Download the latest Ubuntu 24.04 preinstalled server image for Raspberry Pi.
# Usage:
#   ./download_ubuntu_pi_image.sh [ubuntu_series] [release_dir] [decompress]
# Examples:
#   ./download_ubuntu_pi_image.sh
#   ./download_ubuntu_pi_image.sh 24.04 release true
#   ./download_ubuntu_pi_image.sh 24.04 release false

UBUNTU_SERIES="${1:-24.04}"
RELEASE_DIR="${2:-release}"
DECOMPRESS="${3:-true}"

BASE_URL="https://cdimage.ubuntu.com/releases/${UBUNTU_SERIES}/${RELEASE_DIR}"
IMAGES_DIR="$(pwd)/images"

mkdir -p "$IMAGES_DIR"

echo "Discovering latest Ubuntu ${UBUNTU_SERIES} Raspberry Pi server image..."
INDEX_HTML="$(mktemp)"
trap 'rm -f "$INDEX_HTML"' EXIT
curl -fsSL "$BASE_URL/" -o "$INDEX_HTML"

LATEST_XZ="$({
  grep -o 'ubuntu-[0-9][0-9]*\.[0-9][0-9]*\.[0-9][0-9]*-preinstalled-server-arm64+raspi\.img\.xz' "$INDEX_HTML" || true
} | sort -uV | tail -n 1)"

if [[ -z "$LATEST_XZ" ]]; then
  echo "Could not find a preinstalled-server arm64+raspi image at $BASE_URL"
  exit 1
fi

URL="$BASE_URL/$LATEST_XZ"
XZ_PATH="$IMAGES_DIR/$LATEST_XZ"
IMG_PATH="${XZ_PATH%.xz}"

echo "Downloading: $URL"
curl -fL "$URL" -o "$XZ_PATH"

if [[ "$DECOMPRESS" == "true" ]]; then
  echo "Decompressing: $XZ_PATH"
  xz -dkf "$XZ_PATH"
fi

echo "Done."
echo "XZ image:  $XZ_PATH"
if [[ -f "$IMG_PATH" ]]; then
  echo "RAW image: $IMG_PATH"
fi
