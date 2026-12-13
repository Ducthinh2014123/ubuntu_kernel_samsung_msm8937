#!/usr/bin/env bash
set -euo pipefail

if [[ $EUID -ne 0 ]]; then
    echo "Please run with sudo: sudo $0"
    exit 1
fi

DEV=$(blkid -L ubuntu-root || true)
if [[ -z "$DEV" ]]; then
    echo "ERROR: Could not find partition labeled 'ubuntu-root'."
    echo "Check with: lsblk -f"
    exit 1
fi

echo "Found ubuntu-root at: $DEV"

EXISTING_MNT=$(findmnt -n -o TARGET "$DEV" | head -n1 || true)
CLEANUP_MNT=0
if [[ -n "$EXISTING_MNT" ]]; then
    MNT="$EXISTING_MNT"
    echo "Already mounted at: $MNT"
else
    MNT="/tmp/t385_fix_root"
    mkdir -p "$MNT"
    mount "$DEV" "$MNT"
    CLEANUP_MNT=1
    echo "Mounted at: $MNT"
fi

cleanup() {
    sync
    if [[ "$CLEANUP_MNT" -eq 1 ]]; then
        umount "$MNT" 2>/dev/null || true
    fi
}
trap cleanup EXIT

# 1. LightDM auto-login straight to XFCE
mkdir -p "$MNT/etc/lightdm/lightdm.conf.d"
cat > "$MNT/etc/lightdm/lightdm.conf.d/50-autologin.conf" << 'EOF'
[Seat:*]
autologin-user=ubuntu
autologin-user-timeout=0
user-session=xfce
EOF

# 2. LightDM greeter Onboard support (if ever logged out)
mkdir -p "$MNT/etc/lightdm/lightdm-gtk-greeter.conf.d"
cat > "$MNT/etc/lightdm/lightdm-gtk-greeter.conf.d/10-onboard.conf" << 'EOF'
[greeter]
keyboard=onboard
EOF

# 3. XFCE autostart Onboard on-screen keyboard
UBUNTU_UID=$(stat -c '%u' "$MNT/home/ubuntu")
UBUNTU_GID=$(stat -c '%g' "$MNT/home/ubuntu")
mkdir -p "$MNT/home/ubuntu/.config/autostart"
cat > "$MNT/home/ubuntu/.config/autostart/onboard.desktop" << 'EOF'
[Desktop Entry]
Type=Application
Name=Onboard
Comment=On-screen keyboard
Exec=onboard
OnlyShowIn=XFCE;
X-GNOME-Autostart-enabled=true
EOF
chown -R "${UBUNTU_UID}:${UBUNTU_GID}" "$MNT/home/ubuntu/.config"

# 4. Prevent NetworkManager from managing the USB NCM gadget interface
mkdir -p "$MNT/etc/NetworkManager/conf.d"
cat > "$MNT/etc/NetworkManager/conf.d/99-unmanaged-usb0.conf" << 'EOF'
[keyfile]
unmanaged-devices=interface-name:usb0;interface-name:enxdeadbeefcafe;mac:de:ad:be:ef:ca:fe
EOF

# 5. Fix t385-usb-net.sh to find gadget interface by MAC and assign 10.15.19.82/24
cat > "$MNT/usr/local/sbin/t385-usb-net.sh" << 'EOF'
#!/bin/sh
modprobe libcomposite || true
G=/sys/kernel/config/usb_gadget/g1
if [ ! -d "$G" ]; then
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
chmod 755 "$MNT/usr/local/sbin/t385-usb-net.sh"

echo "============================================================"
echo "DONE! Applied:"
echo "  - LightDM autologin -> ubuntu (XFCE)"
echo "  - LightDM greeter keyboard -> onboard"
echo "  - XFCE autostart -> onboard"
echo "  - Fixed USB NCM SSH (10.15.19.82/24 by MAC)"
echo "============================================================"
