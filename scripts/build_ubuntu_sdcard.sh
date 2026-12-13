#!/usr/bin/env bash
set -euo pipefail

# Build script for Ubuntu 24.04 (Noble) ARM64 Desktop + Freedreno GPU
# Target: Samsung Galaxy Tab A 8.0 (2017) LTE — SM-T385 (gta2slte)
# Boot method: lk2nd (on recovery mmcblk0p24) -> extlinux.conf on microSD

if [[ $EUID -ne 0 ]]; then
    echo "Please run with sudo: sudo $0"
    exit 1
fi

WORK_DIR="/home/Ducthinh/ubuntu-t385"
PMOS_DIR="/home/Ducthinh/samsung-t385-postmarketos"
OUT_DIR="$WORK_DIR/out"
ROOTFS="$WORK_DIR/rootfs"
IMG_FILE="$WORK_DIR/ubuntu-t385-sdcard.img"
IMG_SIZE_MB=6144
KVER="7.1.3-msm89x7+"

if [[ ! -f "$OUT_DIR/boot/Image.gz" ]] || [[ ! -d "$OUT_DIR/lib/modules/$KVER" ]]; then
    echo "Error: Kernel output not found in $OUT_DIR"
    exit 1
fi

echo "[1/7] Running debootstrap (Ubuntu 24.04 noble arm64)..."
if [[ -f "$ROOTFS/etc/debian_version" ]] && [[ ! -d "$ROOTFS/debootstrap" ]]; then
    echo " -> Existing rootfs detected, skipping debootstrap."
    cp -f /usr/bin/qemu-aarch64-static "$ROOTFS/usr/bin/"
else
    rm -rf "$ROOTFS"
    mkdir -p "$ROOTFS"
    debootstrap --arch=arm64 --foreign noble "$ROOTFS" http://ports.ubuntu.com/ubuntu-ports
    cp /usr/bin/qemu-aarch64-static "$ROOTFS/usr/bin/"
    chroot "$ROOTFS" /debootstrap/debootstrap --second-stage
fi

echo "[2/7] Configuring APT, hostname, and basic files..."
cat > "$ROOTFS/etc/apt/sources.list" << 'EOF'
deb http://ports.ubuntu.com/ubuntu-ports noble main restricted universe multiverse
deb http://ports.ubuntu.com/ubuntu-ports noble-updates main restricted universe multiverse
deb http://ports.ubuntu.com/ubuntu-ports noble-security main restricted universe multiverse
EOF

echo "gta2slte-ubuntu" > "$ROOTFS/etc/hostname"
cat > "$ROOTFS/etc/hosts" << 'EOF'
127.0.0.1 localhost
127.0.1.1 gta2slte-ubuntu
EOF

echo "[3/7] Installing kernel, DTB, modules, and firmware..."
mkdir -p "$ROOTFS/boot/dtbs/qcom" "$ROOTFS/lib/modules"
cp "$OUT_DIR/boot/Image.gz" "$ROOTFS/boot/vmlinuz-$KVER"
cp "$OUT_DIR/boot/msm8917-samsung-gta2slte.dtb" "$ROOTFS/boot/dtbs/qcom/"
cp -a "$OUT_DIR/lib/modules/$KVER" "$ROOTFS/lib/modules/"

# WCNSS Wi-Fi firmware & calibration from samsung-t385-postmarketos
mkdir -p "$ROOTFS/lib/firmware/wlan/prima"
cp "$PMOS_DIR/device/WCNSS_qcom_wlan_nv.bin" \
   "$PMOS_DIR/device/WCNSS_cfg.dat" \
   "$PMOS_DIR/device/WCNSS_wlan_dictionary.dat" \
   "$PMOS_DIR/device/WCNSS_qcom_cfg.ini" \
   "$ROOTFS/lib/firmware/wlan/prima/"

# Initramfs modules (touchscreen + USB gadget + DRM panel)
mkdir -p "$ROOTFS/etc/initramfs-tools"
cat > "$ROOTFS/etc/initramfs-tools/modules" << 'EOF'
libcomposite
usb_f_ncm
usb_f_rndis
stmfts
i2c-dev
panel-samsung-s6d7aa0
msm
EOF

echo "[4/7] Mounting pseudo-filesystems and installing Ubuntu Desktop + Mesa GPU..."
mount --bind /dev "$ROOTFS/dev"
mount --bind /dev/pts "$ROOTFS/dev/pts"
mount -t proc proc "$ROOTFS/proc"
mount -t sysfs sysfs "$ROOTFS/sys"
cp /etc/resolv.conf "$ROOTFS/etc/resolv.conf"

cleanup_mounts() {
    umount -lf "$ROOTFS/dev/pts" 2>/dev/null || true
    umount -lf "$ROOTFS/dev" 2>/dev/null || true
    umount -lf "$ROOTFS/proc" 2>/dev/null || true
    umount -lf "$ROOTFS/sys" 2>/dev/null || true
}
trap cleanup_mounts EXIT

chroot "$ROOTFS" /bin/bash -e << CHROOT_EOF
export DEBIAN_FRONTEND=noninteractive
apt-get update
apt-get install -y --no-install-recommends \
    ubuntu-standard systemd-sysv initramfs-tools locales sudo \
    network-manager wpasupplicant openssh-server \
    modemmanager libqmi-utils zram-tools \
    linux-firmware \
    xorg xserver-xorg-video-fbdev \
    xfce4 xfce4-goodies lightdm lightdm-gtk-greeter \
    mesa-utils libgl1-mesa-dri libegl-mesa0 libgles2 libglx-mesa0 \
    pipewire-audio wireplumber alsa-ucm-conf pavucontrol \
    blueman onboard dbus-x11 polkitd pkexec

locale-gen en_US.UTF-8

# Create default user: ubuntu / ubuntu
if ! id ubuntu >/dev/null 2>&1; then
    useradd -m -s /bin/bash -G sudo,video,audio,plugdev,netdev,render ubuntu
    echo "ubuntu:ubuntu" | chpasswd
fi
echo "root:ubuntu" | chpasswd

# Configure zram (1.5 GB zstd for 2 GB RAM)
cat > /etc/default/zramswap << 'ZEOF'
ALGO=zstd
PERCENT=75
PRIORITY=100
ZEOF

# Generate initramfs for mainline kernel
depmod -a "$KVER"
update-initramfs -c -k "$KVER"

# Clean apt cache to keep image lean
apt-get clean
rm -rf /var/lib/apt/lists/*
CHROOT_EOF

cleanup_mounts
trap - EXIT

echo "[5/7] Installing SM-T385 (gta2slte) services, UCM audio, and USB debug gadget..."
mkdir -p "$ROOTFS/etc/NetworkManager/conf.d" \
         "$ROOTFS/usr/share/alsa/ucm2/conf.d/samsung-gta2slte" \
         "$ROOTFS/usr/share/alsa/ucm2/conf.d/samsung-gta2slt" \
         "$ROOTFS/usr/share/alsa/ucm2/Samsung/gta2slte" \
         "$ROOTFS/etc/systemd/system" \
         "$ROOTFS/etc/systemd/logind.conf.d" \
         "$ROOTFS/usr/local/sbin"

cp "$PMOS_DIR/device/99-unmanaged-usb0.conf" "$ROOTFS/etc/NetworkManager/conf.d/"
cp "$PMOS_DIR/device/ucm-card.conf" "$ROOTFS/usr/share/alsa/ucm2/conf.d/samsung-gta2slte/samsung-gta2slte.conf"
cp "$PMOS_DIR/device/ucm-card.conf" "$ROOTFS/usr/share/alsa/ucm2/conf.d/samsung-gta2slt/samsung-gta2slt.conf"
cp "$PMOS_DIR/device/ucm-HiFi.conf" "$ROOTFS/usr/share/alsa/ucm2/Samsung/gta2slte/HiFi.conf"
cp "$PMOS_DIR/device/ucm-VoiceCall.conf" "$ROOTFS/usr/share/alsa/ucm2/Samsung/gta2slte/VoiceCall.conf"

# Touch kick & resume services
cp "$PMOS_DIR/device/t385-touch-kick.service" "$ROOTFS/etc/systemd/system/"
cp "$PMOS_DIR/device/t385-touch-resume.service" "$ROOTFS/etc/systemd/system/"
cp "$PMOS_DIR/device/10-t385-lid.conf" "$ROOTFS/etc/systemd/logind.conf.d/"
cp "$PMOS_DIR/device/t385-lid-screen.py" "$ROOTFS/usr/sbin/"
cp "$PMOS_DIR/device/t385-lid-screen.service" "$ROOTFS/etc/systemd/system/"
cp "$PMOS_DIR/device/t385-modem-dpm" "$ROOTFS/usr/sbin/"
chmod 755 "$ROOTFS/usr/sbin/t385-modem-dpm" "$ROOTFS/usr/sbin/t385-lid-screen.py"
cp "$PMOS_DIR/device/t385-modem-dpm.service" "$ROOTFS/etc/systemd/system/"

# Service to mount stock modem/apnhlos partitions read-only and link firmware
cat > "$ROOTFS/usr/local/sbin/t385-load-modem-fw.sh" << 'EOF'
#!/bin/sh
mkdir -p /mnt/modem-fw /mnt/apnhlos-fw /lib/firmware/qcom/msm8917
if [ -e /dev/disk/by-partlabel/modem ]; then
    mount -o ro /dev/disk/by-partlabel/modem /mnt/modem-fw 2>/dev/null || true
    for f in /mnt/modem-fw/image/*; do
        [ -e "$f" ] && ln -sf "$f" /lib/firmware/ 2>/dev/null || true
    done
fi
if [ -e /dev/disk/by-partlabel/apnhlos ]; then
    mount -o ro /dev/disk/by-partlabel/apnhlos /mnt/apnhlos-fw 2>/dev/null || true
    for f in /mnt/apnhlos-fw/image/*; do
        [ -e "$f" ] && ln -sf "$f" /lib/firmware/ 2>/dev/null || true
    done
fi
EOF
chmod 755 "$ROOTFS/usr/local/sbin/t385-load-modem-fw.sh"

cat > "$ROOTFS/etc/systemd/system/t385-modem-fw.service" << 'EOF'
[Unit]
Description=Mount SM-T385 modem/apnhlos firmware partitions
DefaultDependencies=no
After=local-fs.target
Before=NetworkManager.service ModemManager.service

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/t385-load-modem-fw.sh
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
EOF

# USB NCM debug network (10.15.19.82)
cat > "$ROOTFS/usr/local/sbin/t385-usb-net.sh" << 'EOF'
#!/bin/sh
modprobe libcomposite || true
G=/sys/kernel/config/usb_gadget/g1
[ -d "$G" ] && exit 0
mkdir -p "$G"
echo 0x18d1 > "$G/idVendor"
echo 0x4ee7 > "$G/idProduct"
mkdir -p "$G/strings/0x409"
echo "Samsung" > "$G/strings/0x409/manufacturer"
echo "SM-T385 Ubuntu" > "$G/strings/0x409/product"
echo "gta2slte" > "$G/strings/0x409/serialnumber"
mkdir -p "$G/configs/c.1/strings/0x409"
echo "NCM" > "$G/configs/c.1/strings/0x409/configuration"
mkdir -p "$G/functions/ncm.usb0"
echo "de:ad:be:ef:ca:fe" > "$G/functions/ncm.usb0/dev_addr"
echo "ba:ad:f0:0d:ca:fe" > "$G/functions/ncm.usb0/host_addr"
ln -s "$G/functions/ncm.usb0" "$G/configs/c.1/"
UDC=$(ls /sys/class/udc | head -n1)
[ -n "$UDC" ] && echo "$UDC" > "$G/UDC"
sleep 1
ip link set usb0 up 2>/dev/null || true
ip addr add 10.15.19.82/24 dev usb0 2>/dev/null || true
EOF
chmod 755 "$ROOTFS/usr/local/sbin/t385-usb-net.sh"

cat > "$ROOTFS/etc/systemd/system/t385-usb-net.service" << 'EOF'
[Unit]
Description=Setup USB NCM debug network (10.15.19.82)
After=systemd-modules-load.service

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/t385-usb-net.sh
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
EOF

# Enable systemd units
mkdir -p "$ROOTFS/etc/systemd/system/multi-user.target.wants" \
         "$ROOTFS/etc/systemd/system/suspend.target.wants"
for svc in t385-touch-kick.service t385-lid-screen.service t385-modem-dpm.service t385-modem-fw.service t385-usb-net.service; do
    ln -sf "/etc/systemd/system/$svc" "$ROOTFS/etc/systemd/system/multi-user.target.wants/$svc"
done
ln -sf "/etc/systemd/system/t385-touch-resume.service" "$ROOTFS/etc/systemd/system/suspend.target.wants/t385-touch-resume.service"

# Xorg config: modesetting with freedreno DRM
mkdir -p "$ROOTFS/etc/X11/xorg.conf.d"
cat > "$ROOTFS/etc/X11/xorg.conf.d/10-freedreno.conf" << 'EOF'
Section "Device"
    Identifier "MSM Freedreno"
    Driver "modesetting"
    Option "AccelMethod" "glamor"
EndSection
EOF

echo "[6/7] Creating SD card image ($IMG_FILE, ${IMG_SIZE_MB}MB)..."
rm -f "$IMG_FILE"
truncate -s "${IMG_SIZE_MB}M" "$IMG_FILE"
parted -s "$IMG_FILE" mklabel msdos
parted -s "$IMG_FILE" mkpart primary ext2 4MiB 260MiB
parted -s "$IMG_FILE" set 1 boot on
parted -s "$IMG_FILE" mkpart primary ext4 260MiB 100%

LOOP=$(losetup -f --show -P "$IMG_FILE")
cleanup_loop() {
    umount -lf "$WORK_DIR/mnt_boot" 2>/dev/null || true
    umount -lf "$WORK_DIR/mnt_root" 2>/dev/null || true
    losetup -d "$LOOP" 2>/dev/null || true
}
trap cleanup_loop EXIT

mkfs.ext2 -L ubuntu-boot "${LOOP}p1"
mkfs.ext4 -L ubuntu-root "${LOOP}p2"

BOOT_UUID=$(blkid -s UUID -o value "${LOOP}p1")
ROOT_UUID=$(blkid -s UUID -o value "${LOOP}p2")

mkdir -p "$WORK_DIR/mnt_boot" "$WORK_DIR/mnt_root"
mount "${LOOP}p1" "$WORK_DIR/mnt_boot"
mount "${LOOP}p2" "$WORK_DIR/mnt_root"

echo "[7/7] Populating boot and root partitions..."
cp "$ROOTFS/boot/vmlinuz-$KVER" "$WORK_DIR/mnt_boot/Image.gz"
cp "$ROOTFS/boot/initrd.img-$KVER" "$WORK_DIR/mnt_boot/initrd.img"
mkdir -p "$WORK_DIR/mnt_boot/dtbs/qcom" "$WORK_DIR/mnt_boot/extlinux"
cp "$ROOTFS/boot/dtbs/qcom/msm8917-samsung-gta2slte.dtb" "$WORK_DIR/mnt_boot/dtbs/qcom/"

cat > "$WORK_DIR/mnt_boot/extlinux/extlinux.conf" << EOF
DEFAULT ubuntu
TIMEOUT 10

LABEL ubuntu
    MENU LABEL Ubuntu 24.04 Desktop (SM-T385)
    KERNEL /Image.gz
    INITRD /initrd.img
    FDT /dtbs/qcom/msm8917-samsung-gta2slte.dtb
    APPEND clk_ignore_unused pd_ignore_unused rw root=UUID=$ROOT_UUID rootwait console=tty0
EOF

cat > "$ROOTFS/etc/fstab" << EOF
UUID=$ROOT_UUID / ext4 defaults,noatime 0 1
UUID=$BOOT_UUID /boot ext2 defaults 0 2
EOF

cp -a "$ROOTFS/." "$WORK_DIR/mnt_root/"
rm -f "$WORK_DIR/mnt_root/usr/bin/qemu-aarch64-static"

sync
cleanup_loop
trap - EXIT

echo "============================================================"
echo "DONE! SD card image ready: $IMG_FILE"
echo "Flash to SD card (replace /dev/sdX carefully!):"
echo "  sudo dd if=$IMG_FILE of=/dev/sdX bs=4M status=progress conv=fsync"
echo "And flash lk2nd to recovery (mmcblk0p24) for dual-boot:"
echo "  heimdall flash --RECOVERY $PMOS_DIR/lk2nd/lk2nd-gta2slte.img"
echo "============================================================"
