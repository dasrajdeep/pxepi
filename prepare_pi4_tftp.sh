#!/usr/bin/env bash
set -euo pipefail

# Populate Raspberry Pi 4 netboot files under tftp/rpi4 from a mounted boot partition.
# Usage: ./prepare_pi4_tftp.sh /media/$USER/bootfs [PI_SERIAL_HEX]

SRC_BOOTFS="${1:-}"
PI_SERIAL="${2:-}"
DST_DIR="$(pwd)/tftp/rpi4"

if [[ -z "$SRC_BOOTFS" ]]; then
  echo "Usage: $0 <mounted-bootfs-path> [pi-serial-hex]"
  echo "Example: $0 /media/$USER/system-boot a6f6e5d2"
  exit 1
fi

if [[ ! -d "$SRC_BOOTFS" ]]; then
  echo "Source bootfs path does not exist: $SRC_BOOTFS"
  exit 1
fi

mkdir -p "$DST_DIR"

# Copy full boot payload so firmware, DTBs, overlays, kernel, and initramfs are all present.
rsync -a --delete "$SRC_BOOTFS"/ "$DST_DIR"/

# Ensure basic files exist; if missing, provide safe placeholders.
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

if [[ -n "$PI_SERIAL" ]]; then
  mkdir -p "$(pwd)/tftp/$PI_SERIAL"
  for f in start4.elf fixup4.dat config.txt cmdline.txt; do
    if [[ -f "$DST_DIR/$f" ]]; then
      ln -sfn ../rpi4/$f "$(pwd)/tftp/$PI_SERIAL/$f"
    fi
  done
  if [[ -d "$DST_DIR/overlays" ]]; then
    ln -sfn ../rpi4/overlays "$(pwd)/tftp/$PI_SERIAL/overlays"
  fi
  echo "Created serial-specific links in tftp/$PI_SERIAL"
fi

echo "Pi 4 TFTP payload ready in tftp/rpi4"
echo "Next: restart DHCP container and watch TFTP requests (port 69)."
