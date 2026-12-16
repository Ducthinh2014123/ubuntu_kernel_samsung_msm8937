#!/usr/bin/env bash
set -euo pipefail

# Build script for Ubuntu 24.04 (Noble) ARM64 KDE Plasma (minimal, lightweight)
# Target: Samsung Galaxy Tab A 8.0 (2017) LTE — SM-T385 (gta2slte)
# Includes all verified SM-T385 mainline 7.1.3 hardware fixes:
#   - Fixed DTB (qcom,sd-lines = <0>) for TFA9890 loudspeaker
#   - apnhlos + modem firmware symlinks (wcnss.*, adsp.*, venus.*)
#   - SM5703 nCHGEN (TLMM GPIO 129 LOW) charging fix + UPower notify
#   - LightDM (lighter than SDDM) autologin into Plasma X11 session
#   - zram-tools, PipeWire, wcn36xx, USB SSH (10.15.19.82), POSIX switchers

if [[ $EUID -ne 0 ]]; then
    echo "Please run with sudo: sudo $0"
    exit 1
fi

WORK_DIR="/home/Ducthinh/ubuntu-t385"
PMOS_DIR="/home/Ducthinh/samsung-t385-postmarketos"
OUT_DIR="$WORK_DIR/out"
ROOTFS="$WORK_DIR/rootfs-kde"
IMG_FILE="$WORK_DIR/ubuntu-t385-kde-sdcard.img"
IMG_SIZE_MB=4096
KVER="7.1.3-msm89x7+"
DTB_SRC="$OUT_DIR/boot/msm8917-samsung-gta2slte-sd0.dtb"
[[ -f "$DTB_SRC" ]] || DTB_SRC="$OUT_DIR/boot/msm8917-samsung-gta2slte.dtb"

if [[ ! -f "$OUT_DIR/boot/Image.gz" ]] || [[ ! -d "$OUT_DIR/lib/modules/$KVER" ]]; then
    echo "ERROR: Built kernel/modules not found in $OUT_DIR"
    exit 1
fi

mkdir -p "$ROOTFS"

echo "[1/7] Running debootstrap (Ubuntu 24.04 noble arm64 minimal)..."
if [[ -f "$ROOTFS/etc/debian_version" && ! -d "$ROOTFS/debootstrap" ]]; then
    echo " -> Existing KDE rootfs detected, skipping debootstrap."
else
    debootstrap --arch=arm64 --foreign noble "$ROOTFS" http://ports.ubuntu.com/ubuntu-ports
    cp /usr/bin/qemu-aarch64-static "$ROOTFS/usr/bin/"
    chroot "$ROOTFS" /debootstrap/debootstrap --second-stage
fi

echo "[2/7] Configuring APT, hostname, and locale..."
cat > "$ROOTFS/etc/apt/sources.list" << 'EOF'
deb http://ports.ubuntu.com/ubuntu-ports noble main restricted universe multiverse
deb http://ports.ubuntu.com/ubuntu-ports noble-updates main restricted universe multiverse
deb http://ports.ubuntu.com/ubuntu-ports noble-security main restricted universe multiverse
EOF

echo "gta2slte-kde" > "$ROOTFS/etc/hostname"
cat > "$ROOTFS/etc/hosts" << 'EOF'
127.0.0.1 localhost
127.0.1.1 gta2slte-kde
EOF
echo "nameserver 8.8.8.8" > "$ROOTFS/etc/resolv.conf"
cp -f /usr/bin/qemu-aarch64-static "$ROOTFS/usr/bin/"

echo "[3/7] Installing kernel, fixed DTB (sd-lines=0), modules, and WCNSS config..."
mkdir -p "$ROOTFS/boot/dtbs/qcom" "$ROOTFS/lib/modules" "$ROOTFS/lib/firmware/wlan/prima"
cp "$OUT_DIR/boot/Image.gz" "$ROOTFS/boot/vmlinuz-$KVER"
cp "$DTB_SRC" "$ROOTFS/boot/dtbs/qcom/msm8917-samsung-gta2slte.dtb"
cp -a "$OUT_DIR/lib/modules/$KVER" "$ROOTFS/lib/modules/"

for f in WCNSS_qcom_wlan_nv.bin WCNSS_cfg.dat WCNSS_wlan_dictionary.dat WCNSS_qcom_cfg.ini; do
    [[ -f "$PMOS_DIR/device/$f" ]] && cp "$PMOS_DIR/device/$f" "$ROOTFS/lib/firmware/wlan/prima/"
done

mkdir -p "$ROOTFS/etc/initramfs-tools" "$ROOTFS/etc/modules-load.d"
printf "libcomposite\nusb_f_ncm\n" > "$ROOTFS/etc/initramfs-tools/modules"
echo "wcn36xx" > "$ROOTFS/etc/modules-load.d/wcn36xx.conf"

echo "[4/7] Installing minimal KDE Plasma + LightDM + PipeWire + gpiod + zram..."
mount --bind /dev "$ROOTFS/dev"
mount --bind /dev/pts "$ROOTFS/dev/pts"
mount -t proc proc "$ROOTFS/proc"
mount -t sysfs sysfs "$ROOTFS/sys"
cleanup_chroot() {
    umount -lf "$ROOTFS/dev/pts" 2>/dev/null || true
    umount -lf "$ROOTFS/dev" 2>/dev/null || true
    umount -lf "$ROOTFS/proc" 2>/dev/null || true
    umount -lf "$ROOTFS/sys" 2>/dev/null || true
}
trap cleanup_chroot EXIT

chroot "$ROOTFS" /bin/bash -e << 'CHROOT_EOF'
export DEBIAN_FRONTEND=noninteractive
apt-get update
apt-get install -y --no-install-recommends \
    systemd systemd-sysv udev kmod sudo locales tzdata ca-certificates dbus-x11 \
    initramfs-tools dosfstools parted e2fsprogs rsync \
    openssh-server avahi-daemon network-manager wpasupplicant \
    iproute2 iputils-ping curl wget git htop nano \
    zram-tools i2c-tools gpiod python3 upower \
    lightdm lightdm-gtk-greeter xorg xserver-xorg-input-libinput x11-xserver-utils xinput \
    kde-plasma-desktop kwin-x11 plasma-nm plasma-pa powerdevil bluedevil systemsettings konsole dolphin \
    breeze breeze-icon-theme hicolor-icon-theme librsvg2-common fonts-noto-core \
    mesa-utils libgl1-mesa-dri \
    pipewire pipewire-pulse pipewire-alsa wireplumber alsa-utils \
    bluez rfkill

echo "en_US.UTF-8 UTF-8" > /etc/locale.gen
locale-gen
update-locale LANG=en_US.UTF-8

# Force LightDM as display manager (lighter than SDDM for 2GB RAM)
echo "/usr/sbin/lightdm" > /etc/X11/default-display-manager

# Create default user: ubuntu / ubuntu
if ! id ubuntu >/dev/null 2>&1; then
    useradd -m -s /bin/bash -G sudo,netdev,video,audio,render,plugdev,i2c,bluetooth ubuntu
fi
echo "ubuntu:ubuntu" | chpasswd
echo "root:ubuntu" | chpasswd

systemctl enable ssh avahi-daemon NetworkManager bluetooth lightdm || true
apt-get clean
rm -rf /var/lib/apt/lists/*
CHROOT_EOF

echo "[5/7] Installing SM-T385 KDE configs, firmware links, GPIO 129 charger & initramfs..."
# LightDM autologin into KDE Plasma session
mkdir -p "$ROOTFS/etc/lightdm/lightdm.conf.d"
cat > "$ROOTFS/etc/lightdm/lightdm.conf.d/50-gta2slte-kde.conf" << 'EOF'
[Seat:*]
autologin-user=ubuntu
autologin-user-timeout=0
user-session=plasma
EOF

# Keep Wi-Fi awake & leave USB gadget unmanaged for 10.15.19.82 SSH
mkdir -p "$ROOTFS/etc/NetworkManager/conf.d"
printf "[connection]\nwifi.powersave = 2\n" > "$ROOTFS/etc/NetworkManager/conf.d/wifi-powersave.conf"
printf "[keyfile]\nunmanaged-devices=interface-name:usb0;interface-name:enxdeadbeefcafe;mac:de:ad:be:ef:ca:fe\n" > "$ROOTFS/etc/NetworkManager/conf.d/99-unmanaged-usb0.conf"

# Bump zram to 75% RAM (~1 GB) for smooth Plasma + browser multitasking
if [[ -f "$ROOTFS/etc/default/zramswap" ]]; then
    sed -i 's/^#*PERCENT=.*/PERCENT=75/' "$ROOTFS/etc/default/zramswap"
fi

# Symlink firmware from BOTH apnhlos & modem partitions at boot
cat > "$ROOTFS/usr/local/sbin/t385-modem-fw.sh" << 'EOF'
#!/bin/sh
mkdir -p /mnt/apnhlos /mnt/modem /lib/firmware
if [ -e /dev/disk/by-partlabel/apnhlos ]; then
    mount -o ro /dev/disk/by-partlabel/apnhlos /mnt/apnhlos 2>/dev/null || true
    for f in /mnt/apnhlos/image/wcnss.* /mnt/apnhlos/image/adsp.* /mnt/apnhlos/image/venus.*; do
        [ -e "$f" ] && ln -sf "$f" "/lib/firmware/$(basename "$f")"
    done
fi
if [ -e /dev/disk/by-partlabel/modem ]; then
    mount -o ro /dev/disk/by-partlabel/modem /mnt/modem 2>/dev/null || true
    for f in /mnt/modem/image/adsp.* /mnt/modem/image/wcnss.* /mnt/modem/image/venus.*; do
        [ -e "$f" ] && ln -sf "$f" "/lib/firmware/$(basename "$f")"
    done
fi
EOF
chmod 755 "$ROOTFS/usr/local/sbin/t385-modem-fw.sh"

cat > "$ROOTFS/etc/systemd/system/t385-modem-fw.service" << 'EOF'
[Unit]
Description=Link SM-T385 firmware from apnhlos & modem
DefaultDependencies=no
After=local-fs.target
Before=t385-remoteproc.service

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/t385-modem-fw.sh
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
EOF

# Auto-start WCNSS & ADSP remoteprocs
cat > "$ROOTFS/usr/local/sbin/t385-remoteproc.sh" << 'EOF'
#!/bin/sh
sleep 2
for r in /sys/class/remoteproc/remoteproc*; do
    name=$(cat "$r/name" 2>/dev/null || true)
    state=$(cat "$r/state" 2>/dev/null || true)
    case "$name" in
        *a204000*|*adsp*)
            [ "$state" = "offline" ] && echo start > "$r/state" 2>/dev/null || true
            ;;
    esac
done
EOF
chmod 755 "$ROOTFS/usr/local/sbin/t385-remoteproc.sh"

cat > "$ROOTFS/etc/systemd/system/t385-remoteproc.service" << 'EOF'
[Unit]
Description=Start WCNSS & ADSP remoteprocs
After=t385-modem-fw.service
Wants=t385-modem-fw.service

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/t385-remoteproc.sh
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
EOF

# Enable SM5703 hardware charging (TLMM GPIO 129 LOW, 1.0A limit) & notify UPower
cat > "$ROOTFS/usr/local/sbin/t385-charger-enable.sh" << 'EOF'
#!/bin/sh
gpioset --mode=signal gpiochip0 129=0 &
GPID=$!
trap 'kill $GPID 2>/dev/null || true; exit 0' TERM INT

i2cset -f -y 7 0x49 0x0d 0x12 2>/dev/null || true
i2cset -f -y 7 0x49 0x0f 0x12 2>/dev/null || true

PREV=""
while kill -0 "$GPID" 2>/dev/null; do
    ONLINE=$(cat /sys/class/power_supply/sm5703-charger/online 2>/dev/null || echo 0)
    if [ "$ONLINE" = "1" ]; then
        i2cset -f -y 7 0x49 0x0d 0x12 2>/dev/null || true
        i2cset -f -y 7 0x49 0x0f 0x12 2>/dev/null || true
    fi
    CUR="${ONLINE}:$(cat /sys/class/power_supply/sm5703-battery/status 2>/dev/null)"
    if [ "$CUR" != "$PREV" ]; then
        udevadm trigger --subsystem-match=power_supply 2>/dev/null || true
        PREV="$CUR"
    fi
    sleep 2
done
EOF
chmod 755 "$ROOTFS/usr/local/sbin/t385-charger-enable.sh"

cat > "$ROOTFS/etc/systemd/system/t385-charger-enable.service" << 'EOF'
[Unit]
Description=Enable SM-T385 SM5703 hardware charging (TLMM GPIO 129) & notify UPower
After=local-fs.target upower.service

[Service]
Type=simple
ExecStart=/usr/local/sbin/t385-charger-enable.sh
Restart=always
RestartSec=2

[Install]
WantedBy=multi-user.target
EOF

# USB NCM SSH gadget (10.15.19.82/24, matches by MAC)
cat > "$ROOTFS/usr/local/sbin/t385-usb-net.sh" << 'EOF'
#!/bin/sh
modprobe libcomposite || true
G=/sys/kernel/config/usb_gadget/g1
if [ ! -d "$G" ]; then
    mkdir -p "$G"
    echo 0x18d1 > "$G/idVendor"
    echo 0x4ee7 > "$G/idProduct"
    mkdir -p "$G/strings/0x409"
    echo "Samsung" > "$G/strings/0x409/manufacturer"
    echo "SM-T385 Ubuntu KDE" > "$G/strings/0x409/product"
    echo "gta2slte" > "$G/strings/0x409/serialnumber"
    mkdir -p "$G/configs/c.1/strings/0x409"
    echo "NCM" > "$G/configs/c.1/strings/0x409/configuration"
    mkdir -p "$G/functions/ncm.usb0"
    echo "de:ad:be:ef:ca:fe" > "$G/functions/ncm.usb0/dev_addr"
    echo "ba:ad:f0:0d:ca:fe" > "$G/functions/ncm.usb0/host_addr"
    ln -s "$G/functions/ncm.usb0" "$G/configs/c.1/"
    UDC=$(ls /sys/class/udc | head -n1)
    [ -n "$UDC" ] && echo "$UDC" > "$G/UDC"
fi
IFACE=""
for i in $(seq 1 20); do
    for net in /sys/class/net/*; do
        [ -f "$net/address" ] || continue
        mac=$(cat "$net/address" 2>/dev/null || true)
        if [ "$mac" = "de:ad:be:ef:ca:fe" ]; then
            IFACE=$(basename "$net")
            break 2
        fi
    done
    sleep 0.5
done
if [ -n "$IFACE" ]; then
    ip link set "$IFACE" up 2>/dev/null || true
    ip addr replace 10.15.19.82/24 dev "$IFACE" 2>/dev/null || true
fi
EOF
chmod 755 "$ROOTFS/usr/local/sbin/t385-usb-net.sh"

cat > "$ROOTFS/etc/systemd/system/t385-usb-net.service" << 'EOF'
[Unit]
Description=USB NCM debug SSH network (10.15.19.82)
After=systemd-modules-load.service

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/t385-usb-net.sh
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
EOF

# POSIX octal switchers
cat > "$ROOTFS/usr/local/bin/to-android" << 'EOF'
#!/bin/sh
printf '\001' | dd of=/dev/disk/by-partlabel/param bs=1 count=1 conv=notrunc
dd if=/dev/zero of=/dev/disk/by-partlabel/fota bs=1 count=64 conv=notrunc 2>/dev/null || true
sync
reboot
EOF
chmod 755 "$ROOTFS/usr/local/bin/to-android"

mkdir -p "$ROOTFS/etc/systemd/system/multi-user.target.wants"
for svc in t385-modem-fw.service t385-remoteproc.service t385-charger-enable.service t385-usb-net.service; do
    ln -sf "/etc/systemd/system/$svc" "$ROOTFS/etc/systemd/system/multi-user.target.wants/$svc"
done

# Generate initramfs
chroot "$ROOTFS" update-initramfs -c -k "$KVER"
cleanup_chroot
trap - EXIT

echo "[6/7] Creating SD card image ($IMG_FILE, ${IMG_SIZE_MB}MB)..."
rm -f "$IMG_FILE"
truncate -s "${IMG_SIZE_MB}M" "$IMG_FILE"
parted -s "$IMG_FILE" mklabel msdos
parted -s "$IMG_FILE" mkpart primary ext2 4MiB 260MiB
parted -s "$IMG_FILE" set 1 boot on
parted -s "$IMG_FILE" mkpart primary ext4 260MiB 100%

LOOP=$(losetup -f --show -P "$IMG_FILE")
cleanup_loop() {
    umount -lf "$WORK_DIR/mnt_kde_boot" 2>/dev/null || true
    umount -lf "$WORK_DIR/mnt_kde_root" 2>/dev/null || true
    losetup -d "$LOOP" 2>/dev/null || true
}
trap cleanup_loop EXIT

mkfs.ext2 -L kde-boot "${LOOP}p1"
mkfs.ext4 -L kde-root "${LOOP}p2"

BOOT_UUID=$(blkid -s UUID -o value "${LOOP}p1")
ROOT_UUID=$(blkid -s UUID -o value "${LOOP}p2")

mkdir -p "$WORK_DIR/mnt_kde_boot" "$WORK_DIR/mnt_kde_root"
mount "${LOOP}p1" "$WORK_DIR/mnt_kde_boot"
mount "${LOOP}p2" "$WORK_DIR/mnt_kde_root"

echo "[7/7] Populating boot and root partitions..."
cp "$ROOTFS/boot/vmlinuz-$KVER" "$WORK_DIR/mnt_kde_boot/Image.gz"
cp "$ROOTFS/boot/initrd.img-$KVER" "$WORK_DIR/mnt_kde_boot/initrd.img"
mkdir -p "$WORK_DIR/mnt_kde_boot/dtbs/qcom" "$WORK_DIR/mnt_kde_boot/extlinux"
cp "$ROOTFS/boot/dtbs/qcom/msm8917-samsung-gta2slte.dtb" "$WORK_DIR/mnt_kde_boot/dtbs/qcom/"

cat > "$WORK_DIR/mnt_kde_boot/extlinux/extlinux.conf" << EOF
timeout 1
default ubuntu-kde
label ubuntu-kde
    linux /Image.gz
    initrd /initrd.img
    devicetree /dtbs/qcom/msm8917-samsung-gta2slte.dtb
    append clk_ignore_unused pd_ignore_unused rw root=UUID=$ROOT_UUID rootwait console=tty0
EOF

cat > "$ROOTFS/etc/fstab" << EOF
UUID=$ROOT_UUID / ext4 defaults,noatime 0 1
UUID=$BOOT_UUID /boot ext2 defaults,nofail 0 2
EOF

rsync -aHAX --numeric-ids --exclude='/usr/bin/qemu-aarch64-static' "$ROOTFS/" "$WORK_DIR/mnt_kde_root/"
sync
cleanup_loop
trap - EXIT

echo "============================================================"
echo "DONE! Ubuntu KDE Plasma image ready: $IMG_FILE"
echo "Login: ubuntu / ubuntu (SSH: ubuntu@gta2slte-kde.local or 10.15.19.82)"
echo "Flash to SD card: sudo dd if=$IMG_FILE of=/dev/sdX bs=4M status=progress conv=fsync"
echo "============================================================"
