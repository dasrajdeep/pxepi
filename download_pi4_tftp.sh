#!/usr/bin/env bash
set -euo pipefail

# Download Raspberry Pi firmware boot files for Pi 4 netboot into tftp/rpi4.
# Usage: ./download_pi4_tftp.sh [tag] [pi-serial-hex ...]
# Example tags: stable, 1.20240529, master
# Example serial: 51917fb7

TAG="${1:-stable}"
if [[ $# -gt 0 ]]; then
  shift
fi
SERIALS=("$@")
WORK_DIR="$(mktemp -d)"
DST_DIR="$(pwd)/tftp/rpi4"
TFTP_ROOT="$(pwd)/tftp"

cleanup() {
  rm -rf "$WORK_DIR"
}
trap cleanup EXIT

mkdir -p "$DST_DIR"

if [[ "$TAG" == "master" ]]; then
  ARCHIVE_URL="https://github.com/raspberrypi/firmware/archive/refs/heads/master.tar.gz"
else
  ARCHIVE_URL="https://github.com/raspberrypi/firmware/archive/refs/tags/${TAG}.tar.gz"
fi

echo "Downloading firmware archive: $ARCHIVE_URL"
curl -fL "$ARCHIVE_URL" -o "$WORK_DIR/fw.tar.gz"

tar -xzf "$WORK_DIR/fw.tar.gz" -C "$WORK_DIR"
SRC_BOOT_DIR="$(find "$WORK_DIR" -maxdepth 2 -type d -name boot | head -n 1)"

if [[ -z "$SRC_BOOT_DIR" ]]; then
  echo "Could not locate boot directory in firmware archive."
  exit 1
fi

# Keep Pi-specific payload in a dedicated subtree.
# Preserve local cmdline/config so custom netboot args survive refreshes.
rsync -a --delete --exclude cmdline.txt --exclude config.txt "$SRC_BOOT_DIR"/ "$DST_DIR"/

# Ensure minimal defaults exist for network boot progression.
if [[ ! -f "$DST_DIR/config.txt" ]]; then
  cat > "$DST_DIR/config.txt" <<'EOF'
arm_64bit=1
enable_uart=1
EOF
fi

if [[ ! -f "$DST_DIR/cmdline.txt" ]]; then
  cat > "$DST_DIR/cmdline.txt" <<'EOF'
console=serial0,115200 console=tty1 rootwait ip=dhcp
EOF
fi

# Pi firmware typically requests files from TFTP root after initial handoff.
# Keep x86 iPXE files intact and copy Pi files only.
for item in \
  start4.elf fixup4.dat start.elf fixup.dat \
  bootcode.bin config.txt cmdline.txt pieeprom.sig \
  bcm2711-rpi-4-b.dtb bcm2711-rpi-400.dtb bcm2711-rpi-cm4.dtb bcm2711-rpi-cm4s.dtb \
  kernel8.img; do
  if [[ -e "$DST_DIR/$item" ]]; then
    if [[ -L "$TFTP_ROOT/$item" ]]; then
      rm -f "$TFTP_ROOT/$item"
    fi
    cp -af "$DST_DIR/$item" "$TFTP_ROOT/$item"
  fi
done

# If source firmware does not provide a signature, remove stale placeholders.
if [[ ! -f "$DST_DIR/pieeprom.sig" ]]; then
  rm -f "$TFTP_ROOT/pieeprom.sig"
fi

if [[ -d "$DST_DIR/overlays" ]]; then
  if [[ -L "$TFTP_ROOT/overlays" ]]; then
    rm -f "$TFTP_ROOT/overlays"
  fi
  mkdir -p "$TFTP_ROOT/overlays"
  rsync -a --delete "$DST_DIR/overlays"/ "$TFTP_ROOT/overlays"/
fi

# Pi firmware may request serial-specific paths like <serial>/start4.elf.
for serial in "${SERIALS[@]}"; do
  if [[ ! "$serial" =~ ^[0-9a-fA-F]{8}$ ]]; then
    echo "Skipping invalid serial '$serial' (expected 8 hex chars)."
    continue
  fi

  mkdir -p "$TFTP_ROOT/$serial"
  rsync -a --delete "$DST_DIR"/ "$TFTP_ROOT/$serial"/

  if [[ ! -f "$DST_DIR/pieeprom.sig" ]]; then
    rm -f "$TFTP_ROOT/$serial/pieeprom.sig"
  fi
done

echo "Downloaded Pi firmware files to: $DST_DIR"
echo "Key file check:"
ls -1 "$DST_DIR"/start4.elf "$DST_DIR"/fixup4.dat
