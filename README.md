# Raspberry Pi 4 Netboot Lab (DHCP + TFTP + NFS + Cloud-Init)

This repository contains a working direct-cable netboot setup for Raspberry Pi 4.

Topology:
- Host: Ubuntu machine
- Link: host `eno1` directly connected to Pi4 `eth0`
- PXE subnet: `192.168.2.0/24`
- Host on PXE subnet: `192.168.2.10`
- Pi static lease: `192.168.2.101`

The host provides:
- DHCP (Docker image `networkboot/dhcpd:1.3.0`)
- TFTP (`/home/rajdeepd/Source/nwboot/tftp`)
- NFS root (`/nfs/pi4root`)
- Cloud-init seed (NoCloud)
- Optional NAT internet sharing from host uplink to Pi (`eno1`)

## Repository Layout

- `data/dhcpd.conf`: ISC DHCP config
- `tftp/`: TFTP root used by Pi bootloader
- `imds/cloud-init/`: cloud-init `meta-data` and `user-data`
- `keys/`: SSH keys used by cloud-init user provisioning
- `images/`: downloaded Ubuntu Pi images
- `run_dhcp.sh`: starts DHCP container and keeps `eno1` IP pinned
- `download_pi4_tftp.sh`: downloads Pi firmware into TFTP
- `setup_pi4_nfs_root.sh`: prepares `/nfs/pi4root` and exports it via NFS
- `enable_pi_internet.sh`: enables host NAT/forwarding for Pi internet access
- `set_acls.sh`: grants nginx access to cloud-init files under home directory

## Prerequisites

Host packages/services expected:
- Docker
- NFS server (`nfs-kernel-server`)
- TFTP server (`tftpd-hpa`)
- nginx (serves cloud-init files via HTTP)
- `iptables` and IPv4 forwarding for NAT (optional)

## 1) Download Ubuntu Pi image

Example image used:
- `ubuntu-24.04.4-preinstalled-server-arm64+raspi.img.xz`

Download and unpack to `images/`:

```bash
cd /home/rajdeepd/Source/nwboot/images
curl -fLO https://cdimage.ubuntu.com/releases/24.04/release/ubuntu-24.04.4-preinstalled-server-arm64+raspi.img.xz
xz -dk ubuntu-24.04.4-preinstalled-server-arm64+raspi.img.xz
```

## 2) Prepare TFTP firmware payload

Populate Pi firmware files (includes serial-specific tree if provided):

```bash
cd /home/rajdeepd/Source/nwboot
./download_pi4_tftp.sh master 51917fb7
```

Notes:
- `51917fb7` is an example Pi serial directory requested by bootloader.
- `download_pi4_tftp.sh` preserves local `cmdline.txt` and `config.txt` customizations.

## 3) Mount image root partition (p2)

`setup_pi4_nfs_root.sh` expects a mounted Linux rootfs (not boot partition).

```bash
sudo mkdir -p /mnt/pi-rootfs
LOOP_DEV=$(sudo losetup -Pf --show /home/rajdeepd/Source/nwboot/images/ubuntu-24.04.4-preinstalled-server-arm64+raspi.img)
echo "$LOOP_DEV"
lsblk -f "$LOOP_DEV"
sudo mount "${LOOP_DEV}p2" /mnt/pi-rootfs
ls -l /mnt/pi-rootfs/etc/os-release
```

If `/etc/os-release` is missing, you mounted the wrong partition.

## 4) Build/export NFS root and seed cloud-init

```bash
cd /home/rajdeepd/Source/nwboot
./setup_pi4_nfs_root.sh /mnt/pi-rootfs
```

This script:
- syncs rootfs to `/nfs/pi4root`
- creates required runtime mount points (`/dev`, `/proc`, `/sys`, `/run`, `/tmp`)
- seeds NoCloud data from `imds/cloud-init/`
- publishes matching kernel/initrd into TFTP
- ensures NFS export exists and restarts `nfs-kernel-server`

Cleanup loop mount:

```bash
sudo umount /mnt/pi-rootfs
sudo losetup -d "$LOOP_DEV"
```

## 5) Verify boot cmdline/config

Active files typically used by Pi:
- `tftp/51917fb7/config.txt`
- `tftp/51917fb7/cmdline.txt`

Expected key values:
- NFS root in `cmdline.txt`:
  - `root=/dev/nfs`
  - `nfsroot=192.168.2.10:/nfs/pi4root,...`
- cloud-init seed hint in `cmdline.txt`:
  - `ds=nocloud-net;s=http://192.168.2.10/cloud-init/`
- kernel/initrd selected in `config.txt`.

## 6) Start DHCP service

```bash
cd /home/rajdeepd/Source/nwboot
./run_dhcp.sh
```

Behavior:
- ensures `eno1` has `192.168.2.10/24`
- keeps re-applying the IP every 2s to survive link flaps during Pi boot
- runs `networkboot/dhcpd:1.3.0` with host networking

## 7) Enable internet for Pi over direct cable (optional)

```bash
cd /home/rajdeepd/Source/nwboot
./enable_pi_internet.sh eno1
```

This enables:
- `net.ipv4.ip_forward=1`
- iptables MASQUERADE from `192.168.2.0/24` to host uplink interface
- FORWARD rules for traffic in/out

Important:
- DHCP gateway (`option routers`) is set to `192.168.2.10` in `data/dhcpd.conf`.

## 8) Cloud-init behavior

Cloud-init source files in repo:
- `imds/cloud-init/meta-data`
- `imds/cloud-init/user-data`

To verify cloud-init succeeded on running Pi:

```bash
sudo cloud-init status --long
sudo cloud-init query ds
sudo cloud-init query userdata
sudo tail -n 200 /var/log/cloud-init.log
sudo tail -n 200 /var/log/cloud-init-output.log
```

From host (NFS root):

```bash
sudo grep -E "Loaded datasource|DataSource" /nfs/pi4root/var/log/cloud-init.log | tail -n 20
```

You want `NoCloud`, not `DataSourceNone`.

## 9) Common Troubleshooting

### A) `404` from nginx for cloud-init files

Check ACLs and reload nginx:

```bash
cd /home/rajdeepd/Source/nwboot
./set_acls.sh
```

### B) `VFS: unable to mount root fs`

Usually bad/missing `root=` / `nfsroot=` in `cmdline.txt`.

### C) `requested init ... failed error -2`

Usually kernel/userspace mismatch. Re-run `setup_pi4_nfs_root.sh` so TFTP kernel/initrd matches `/nfs/pi4root` modules.

### D) Boot hangs and `journald blocked`

Often NFS I/O stall. Verify NFS listeners and exports:

```bash
systemctl is-active nfs-kernel-server
showmount -e 127.0.0.1
rpcinfo -p 127.0.0.1
```

### E) apt lock on first boot

If Pi has no internet, cloud-init package install can hang. Current `user-data` disables package update/upgrade.

## 10) Security Notes

- Use SSH keys only when possible.
- Do not store plaintext passwords in `user-data`.
- Rotate any temporary credentials and host keys if this environment was shared.
- Consider persisting iptables rules with `iptables-persistent` if needed across reboot.

## Quick Boot Checklist

1. `./download_pi4_tftp.sh master 51917fb7`
2. Mount image `p2` at `/mnt/pi-rootfs`
3. `./setup_pi4_nfs_root.sh /mnt/pi-rootfs`
4. `./enable_pi_internet.sh eno1` (if internet needed)
5. `./run_dhcp.sh`
6. Power-cycle Pi
