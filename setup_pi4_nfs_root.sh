#!/usr/bin/env bash
set -euo pipefail

# Build and export a Pi4 NFS root from a mounted Linux root filesystem.
# Usage: ./setup_pi4_nfs_root.sh <mounted-rootfs-path>

SRC_ROOTFS="${1:-}"
DST_ROOTFS="/nfs/pi4root"
EXPORTS_FILE="/etc/exports"
EXPORT_LINE="/nfs/pi4root 192.168.2.0/24(rw,sync,no_subtree_check,no_root_squash)"
TFTP_ROOT="$(pwd)/tftp"
SEED_SRC_DIR="$(pwd)/imds/cloud-init"
PROVISIONER_SRC="$(pwd)/pi-provision-sd.sh"

if [[ -z "$SRC_ROOTFS" ]]; then
  echo "Usage: $0 <mounted-rootfs-path>"
  echo "Example: $0 /media/$USER/rootfs"
  exit 1
fi

if [[ ! -d "$SRC_ROOTFS" ]]; then
  echo "Source rootfs path does not exist: $SRC_ROOTFS"
  exit 1
fi

if [[ ! -f "$SRC_ROOTFS/etc/os-release" ]]; then
  echo "Error: $SRC_ROOTFS is not a Linux root filesystem (missing /etc/os-release)."
  echo "Hint: mount the image root partition (usually p2), not the boot partition (p1)."
  exit 1
fi

if [[ ! -d "$SRC_ROOTFS/lib/modules" && ! -d "$SRC_ROOTFS/usr/lib/modules" ]]; then
  echo "Error: no kernel modules directory found under $SRC_ROOTFS."
  echo "Hint: this is likely not the root partition. Mount p2 and retry."
  exit 1
fi

echo "Creating $DST_ROOTFS ..."
sudo mkdir -p "$DST_ROOTFS"

echo "Copying rootfs to $DST_ROOTFS (this may take a while) ..."
sudo rsync -aHAX --delete \
  --exclude /dev --exclude /proc --exclude /sys --exclude /run --exclude /tmp \
  "$SRC_ROOTFS"/ "$DST_ROOTFS"/

echo "Creating required runtime mount points in $DST_ROOTFS ..."
sudo mkdir -p "$DST_ROOTFS/dev" "$DST_ROOTFS/proc" "$DST_ROOTFS/sys" "$DST_ROOTFS/run" "$DST_ROOTFS/tmp"
sudo chmod 1777 "$DST_ROOTFS/tmp"

echo "Seeding cloud-init NoCloud data into rootfs ..."
if [[ -f "$SEED_SRC_DIR/user-data" && -f "$SEED_SRC_DIR/meta-data" ]]; then
  sudo mkdir -p "$DST_ROOTFS/var/lib/cloud/seed/nocloud-net"
  sudo cp -f "$SEED_SRC_DIR/user-data" "$DST_ROOTFS/var/lib/cloud/seed/nocloud-net/user-data"
  sudo cp -f "$SEED_SRC_DIR/meta-data" "$DST_ROOTFS/var/lib/cloud/seed/nocloud-net/meta-data"

  sudo mkdir -p "$DST_ROOTFS/etc/cloud/cloud.cfg.d"
  cat <<'EOF' | sudo tee "$DST_ROOTFS/etc/cloud/cloud.cfg.d/99-nocloud-local-seed.cfg" >/dev/null
datasource_list: [ NoCloud, None ]
datasource:
  NoCloud:
    seedfrom: file:///var/lib/cloud/seed/nocloud-net/
EOF
else
  echo "Warning: cloud-init seed files not found in $SEED_SRC_DIR"
fi

echo "Installing optional one-shot SD provisioner service ..."
if [[ -f "$PROVISIONER_SRC" ]]; then
  sudo install -D -m 0755 "$PROVISIONER_SRC" "$DST_ROOTFS/usr/local/sbin/pi-provision-sd.sh"
  sudo mkdir -p "$DST_ROOTFS/etc/systemd/system/multi-user.target.wants"
  cat <<'EOF' | sudo tee "$DST_ROOTFS/etc/systemd/system/pi-provision-sd.service" >/dev/null
[Unit]
Description=One-shot SD provisioning from network root
After=network-online.target
Wants=network-online.target

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/pi-provision-sd.sh
StandardOutput=journal+console
StandardError=journal+console

[Install]
WantedBy=multi-user.target
EOF
  sudo ln -sf ../pi-provision-sd.service "$DST_ROOTFS/etc/systemd/system/multi-user.target.wants/pi-provision-sd.service"
else
  echo "Warning: $PROVISIONER_SRC not found; skipping SD provisioner install."
fi

echo "Adjusting fstab for netboot rootfs ..."
if [[ -f "$DST_ROOTFS/etc/fstab" ]]; then
  sudo cp "$DST_ROOTFS/etc/fstab" "$DST_ROOTFS/etc/fstab.bak"
  sudo awk '($2 != "/" && $2 != "/boot" && $2 != "/boot/firmware") { print }' "$DST_ROOTFS/etc/fstab.bak" | sudo tee "$DST_ROOTFS/etc/fstab" >/dev/null
fi

echo "Publishing matching kernel/initrd into TFTP ..."
MODULES_DIR="$DST_ROOTFS/lib/modules"
if [[ ! -d "$MODULES_DIR" ]]; then
  MODULES_DIR="$DST_ROOTFS/usr/lib/modules"
fi

KVER=""
if [[ -d "$MODULES_DIR" ]]; then
  KVER="$(ls "$MODULES_DIR" | sort -V | tail -n 1)"
fi

if [[ -n "$KVER" ]]; then
  KERNEL_SRC="$DST_ROOTFS/boot/vmlinuz-$KVER"
  INITRD_SRC="$DST_ROOTFS/boot/initrd.img-$KVER"
  KERNEL_DST="vmlinuz-$KVER"
  INITRD_DST="initrd.img-$KVER"

  if [[ -f "$KERNEL_SRC" ]]; then
    sudo chmod a+r "$KERNEL_SRC"
    sudo cp -f "$KERNEL_SRC" "$TFTP_ROOT/$KERNEL_DST"
    sudo cp -f "$KERNEL_SRC" "$TFTP_ROOT/51917fb7/$KERNEL_DST" 2>/dev/null || true
  fi

  if [[ -f "$INITRD_SRC" ]]; then
    sudo cp -f "$INITRD_SRC" "$TFTP_ROOT/$INITRD_DST"
    sudo cp -f "$INITRD_SRC" "$TFTP_ROOT/51917fb7/$INITRD_DST" 2>/dev/null || true
  fi

  echo "Published: $KERNEL_DST and $INITRD_DST"
else
  echo "Warning: could not detect kernel version under $MODULES_DIR."
fi

echo "Ensuring NFS export exists ..."
if ! grep -q '^/nfs/pi4root ' "$EXPORTS_FILE"; then
  echo "$EXPORT_LINE" | sudo tee -a "$EXPORTS_FILE" >/dev/null
fi

echo "Applying exports and restarting NFS server ..."
sudo exportfs -ra
sudo systemctl restart nfs-kernel-server

echo "Done."
echo "Now reboot Pi and watch boot logs."
