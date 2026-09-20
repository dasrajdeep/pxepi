#!/usr/bin/env bash
set -euo pipefail

# One-shot installer: when booted from network root, clone current system onto local SD.
# Trigger: add 'nwboot.provision_sd=1' to kernel cmdline.

TARGET_DEV="${1:-/dev/mmcblk0}"
BOOT_SIZE_MIB="${BOOT_SIZE_MIB:-256}"
PI_SERIAL="$(tr -d '\0' < /proc/device-tree/serial-number 2>/dev/null || true)"
PI_SERIAL="${PI_SERIAL:-unknown}"
MARKER_DIR="/var/lib/nwboot"
MARKER_FILE="${MARKER_DIR}/provisioned-from-network-${PI_SERIAL}"
LOG_FILE="/var/log/pi-sd-provision.log"

exec > >(tee -a "$LOG_FILE") 2>&1

if [[ "$(id -u)" -ne 0 ]]; then
  echo "Must run as root."
  exit 1
fi

if ! grep -qw "nwboot.provision_sd=1" /proc/cmdline; then
  echo "Provision flag not set; skipping."
  exit 0
fi

ROOT_SRC="$(findmnt -n -o SOURCE / || true)"
if [[ "$ROOT_SRC" != *":"* ]] && [[ "$ROOT_SRC" != "rootfs" ]]; then
  echo "Current root appears local ($ROOT_SRC); skipping."
  exit 0
fi

if [[ -f "$MARKER_FILE" ]]; then
  echo "Already provisioned before; skipping."
  exit 0
fi

if [[ ! -b "$TARGET_DEV" ]]; then
  echo "Target device does not exist: $TARGET_DEV"
  exit 1
fi

if [[ "$TARGET_DEV" == "$ROOT_SRC"* ]]; then
  echo "Refusing to overwrite active root device: $TARGET_DEV"
  exit 1
fi

echo "Provisioning $TARGET_DEV from network-booted root ..."

swapoff -a || true
umount "${TARGET_DEV}"* 2>/dev/null || true

wipefs -af "$TARGET_DEV"
cat <<EOF | sfdisk "$TARGET_DEV"
label: dos
,${BOOT_SIZE_MIB}MiB,c,*
,,83
EOF

udevadm settle
partprobe "$TARGET_DEV" || true
sleep 1

if [[ "$TARGET_DEV" =~ mmcblk|nvme ]]; then
  P1="${TARGET_DEV}p1"
  P2="${TARGET_DEV}p2"
else
  P1="${TARGET_DEV}1"
  P2="${TARGET_DEV}2"
fi

mkfs.vfat -F 32 -n system-boot "$P1"
mkfs.ext4 -F -L writable "$P2"

TARGET_ROOT="/mnt/provision-target-root"
TARGET_BOOT="/mnt/provision-target-boot"
ROOT_ARCHIVE=""
BOOT_ARCHIVE=""
ARCHIVE_DIR="/var/lib/nwboot/archives"
ROOT_ARCHIVE_PATH="${ARCHIVE_DIR}/rootfs.tar.gz"
BOOT_ARCHIVE_PATH="${ARCHIVE_DIR}/boot.tar.gz"
mkdir -p "$TARGET_ROOT" "$TARGET_BOOT"

cleanup() {
  sync || true
  rm -f "$ROOT_ARCHIVE" "$BOOT_ARCHIVE" 2>/dev/null || true
  mountpoint -q "$TARGET_BOOT" && umount "$TARGET_BOOT" || true
  mountpoint -q "$TARGET_ROOT" && umount "$TARGET_ROOT" || true
}
trap cleanup EXIT

mount "$P2" "$TARGET_ROOT"
mkdir -p "$TARGET_ROOT/boot/firmware"
mount "$P1" "$TARGET_BOOT"

ROOT_ARCHIVE="$(mktemp /tmp/pi-rootfs-XXXXXX.tar.gz)"
BOOT_ARCHIVE="$(mktemp /tmp/pi-boot-XXXXXX.tar.gz)"

echo "Preparing root filesystem archive ..."
if [[ -f "$ROOT_ARCHIVE_PATH" ]]; then
  echo "Using prebuilt root filesystem archive from $ROOT_ARCHIVE_PATH"
  cp "$ROOT_ARCHIVE_PATH" "$TARGET_ROOT/rootfs.tar.gz"
else
  echo "Creating root filesystem archive ..."
  tar -czf "$ROOT_ARCHIVE" --numeric-owner --no-acls --no-xattrs --warning=no-file-changed \
    --exclude='./dev' --exclude='./proc' --exclude='./sys' --exclude='./run' --exclude='./tmp' \
    --exclude='./mnt' --exclude='./media' --exclude='./lost+found' \
    --exclude='./var/lib/nwboot/archives' \
    --dereference \
    -C / .
  cp "$ROOT_ARCHIVE" "$TARGET_ROOT/rootfs.tar.gz"
fi

echo "Extracting root filesystem archive ..."
tar -xzf "$TARGET_ROOT/rootfs.tar.gz" -C "$TARGET_ROOT" --warning=no-file-changed --no-same-owner --overwrite
rm -f "$TARGET_ROOT/rootfs.tar.gz"

BOOT_SRC_DIR=""
if [[ -d /boot/firmware ]]; then
  BOOT_SRC_DIR="/boot/firmware"
elif [[ -d /boot ]]; then
  BOOT_SRC_DIR="/boot"
fi

if [[ -n "$BOOT_SRC_DIR" ]]; then
  if [[ -f "$BOOT_ARCHIVE_PATH" ]]; then
    echo "Using prebuilt boot firmware archive from $BOOT_ARCHIVE_PATH"
    cp "$BOOT_ARCHIVE_PATH" "$TARGET_BOOT/boot.tar.gz"
  else
    echo "Creating boot firmware archive from $BOOT_SRC_DIR ..."
    tar -czf "$BOOT_ARCHIVE" --numeric-owner --no-acls --no-xattrs --warning=no-file-changed \
      --dereference -C "$BOOT_SRC_DIR" .
    cp "$BOOT_ARCHIVE" "$TARGET_BOOT/boot.tar.gz"
  fi
  echo "Extracting boot firmware archive ..."
  tar -xzf "$TARGET_BOOT/boot.tar.gz" -C "$TARGET_BOOT" --warning=no-file-changed --no-same-owner --overwrite
  rm -f "$TARGET_BOOT/boot.tar.gz"
else
  echo "No boot firmware source directory found under /boot/firmware or /boot; skipping boot payload copy."
fi

cat > "$TARGET_ROOT/etc/fstab" <<'EOF'
LABEL=writable  /              ext4  defaults,noatime  0  1
LABEL=system-boot /boot/firmware vfat  defaults          0  2
proc            /proc          proc  defaults          0  0
EOF

if [[ -f "$TARGET_BOOT/cmdline.txt" ]]; then
  OLD_CMDLINE="$(tr -s ' ' < "$TARGET_BOOT/cmdline.txt")"
  CLEAN_CMDLINE="$(echo "$OLD_CMDLINE" | sed -E \
    -e 's@(^| )root=[^ ]+@ @g' \
    -e 's@(^| )nfsroot=[^ ]+@ @g' \
    -e 's@(^| )rootfstype=nfs[^ ]*@ @g' \
    -e 's@(^| )nfsvers=[^ ]+@ @g' \
    -e 's@(^| )nwboot\.provision_sd=1@ @g')"
  echo "root=LABEL=writable rootwait rw $(echo "$CLEAN_CMDLINE" | xargs)" > "$TARGET_BOOT/cmdline.txt"
else
  echo "root=LABEL=writable rootwait rw console=serial0,115200 console=tty1" > "$TARGET_BOOT/cmdline.txt"
fi

mkdir -p "$MARKER_DIR"
touch "$MARKER_FILE"

mkdir -p "$TARGET_ROOT$MARKER_DIR"
touch "$TARGET_ROOT$MARKER_FILE"

sync
umount "$TARGET_BOOT"
umount "$TARGET_ROOT"
trap - EXIT

echo "Provisioning completed to $TARGET_DEV"
echo "Next: boot from local SD. If network boot has higher priority, stop DHCP/TFTP or adjust Pi boot order."
reboot
