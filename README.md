# Ubuntu 24.04 Kernel & DTS — Samsung Galaxy Tab A 8.0 (2017) LTE (`SM-T385` / `gta2slte`)

Mainline Linux **`7.1.3-msm89x7+`** kernel config, patches, and device tree used to run **Ubuntu 24.04 (Noble) ARM64 Desktop** (XFCE + `freedreno` Adreno 306 GPU) on a **Samsung Galaxy Tab A 8.0 (2017) LTE (`SM-T385` / `gta2slte`, Qualcomm MSM8917)**, dual-booted with **LineageOS 24.0** (4.19 + KernelSU).

Based on:
- [`msm89x7-mainline/linux`](https://github.com/msm89x7-mainline/linux) (`v7.1.3-r1`)
- [`akprof2000/samsung-t385-postmarketos`](https://github.com/akprof2000/samsung-t385-postmarketos)

## Hardware Status (Ubuntu 24.04 ARM64)

| Subsystem | Status | Notes |
|---|---|---|
| Boot (`lk2nd` → `extlinux`) | ✅ | `lk2nd` in `recovery`, `extlinux.conf` in `cache` (300 MB), rootfs on microSD |
| Dual-boot switch | ✅ | 1-byte switch in `param` offset `0x00`: `0x01` = Android, `0x02` = Ubuntu |
| Display (`BOE TV080WXM`) | ✅ | 800×1280 @ 60 Hz |
| Touchscreen (`stmfts`) | ✅ | Working out of the box with `t385-touch-kick.service` |
| GPU (`Adreno 306`) | ✅ | `freedreno FD306A`, OpenGL 3.1 / GLES 3.0 / Mesa 25.2.8 |
| Wi-Fi (`wcn36xx`) | ✅ | 2.4 GHz & 5 GHz (needs `wcnss` remoteproc + NV calibration from your own device) |
| Bluetooth | ✅ | Tested with HID keyboard & A2DP audio |
| Bottom Loudspeaker (`NXP TFA9890`) | ✅ | Fixed via **`qcom,sd-lines = <0>;`** (stock mainline `snd_soc_tfa989x`, no `Tfa9890.cnt` needed!) |
| Earpiece (`EAR_S`) | ✅ | `PRI_MI2S_RX` |
| Auto-rotate (`lis2hh12`) | ✅ | Synced with `xrandr` + `xinput` |
| Battery / Charger (`sm5703`) | ✅ | Fixed via **`nCHGEN` = TLMM GPIO 129 LOW** (`gpioset --mode=signal gpiochip0 129=0`) + `udevadm trigger` for `UPower` (enables real charging, `STATUS3=0x03`, lightning icon ⚡) |
| USB-C OTG Host | ✅ | Works with `dr_mode = "host"` (`0018` patch) + `SM5703 OperationMode = 7` (`i2cset -f -y 7 0x49 0x0c 0x57` for 5V VBUS boost) |

## Key Fix: `TFA9890` Bottom Loudspeaker

In `dts/msm8917-samsung-gta2slte.dts`, the upstream `gta2slte` port had:

```dts
&q6afedai {
	dai@22 {
		reg = <QUATERNARY_MI2S_RX>;
		qcom,sd-lines = <1>;
	};
};
```

Changing it to **`qcom,sd-lines = <0>;`** enables the bottom loudspeaker (`NXP TFA9890` at `7af6000.i2c`, `0x34`) using the stock mainline **`snd_soc_tfa989x`** driver in bypass mode (`CFE=0`) — **no proprietary `Tfa9890.cnt` blob required**.

Pair it with `audio/HiFi.conf` (installed to `/usr/share/alsa/ucm2/Samsung/gta2slte/HiFi.conf`). For extra loudness in bypass mode:

```bash
sudo i2cset -f -y 8 0x34 0x05 0x9213 w   # clear BAT_PROT bit 15
sudo i2cset -f -y 8 0x34 0x06 0x0000 w   # 0 dB hardware volume
wpctl set-volume -l 1.5 @DEFAULT_AUDIO_SINK@ 1.5
```

## Dual-Boot Switch (`param` byte `0x00`)

On `SM-T385`, `aboot` latches boot mode using the first byte of the `param` partition:
- **`0x01`** → boot **Android / LineageOS 24.0** (`boot` / `mmcblk0p23`)
- **`0x02`** → boot **Ubuntu 24.04** (`recovery` / `mmcblk0p24` → `lk2nd` → `extlinux.conf` in `cache`)

## Building the Kernel

```bash
git clone --depth 1 --branch v7.1.3-r1 https://github.com/msm89x7-mainline/linux
cd linux
for p in ../patches/*.patch; do patch -p1 < "$p"; done
cp ../dts/msm8917-samsung-gta2slte.dts ../dts/gta2slte_wcnss_pronto.dtsi arch/arm64/boot/dts/qcom/
echo 'dtb-$(CONFIG_ARCH_QCOM) += msm8917-samsung-gta2slte.dtb' >> arch/arm64/boot/dts/qcom/Makefile
cp ../config/config-postmarketos-qcom-msm89x7.aarch64 .config

./scripts/config --disable DEBUG_INFO_BTF --disable DEBUG_INFO_BTF_MODULES --enable SECURITY_APPARMOR
make ARCH=arm64 LLVM=1 olddefconfig
make -j$(nproc) ARCH=arm64 LLVM=1 Image.gz modules qcom/msm8917-samsung-gta2slte.dtb
```

## Repository Contents

- `dts/` — `msm8917-samsung-gta2slte.dts` (with `qcom,sd-lines = <0>;` fix) & `gta2slte_wcnss_pronto.dtsi`
- `patches/` — kernel patches (`0001`–`0016` from `samsung-t385-postmarketos`)
- `config/` — base kernel config (`config-postmarketos-qcom-msm89x7.aarch64`)
- `audio/` — working PipeWire/ALSA UCM `HiFi.conf` for `TFA9890`
- `scripts/` — `build_ubuntu_sdcard.sh`, `build_ubuntu_server_sdcard.sh` (minimal headless **Ubuntu 24.04 Server**, `~179 MB` RAM, `~569 MB` disk), `fix_sdcard_desktop.sh`, and TFA9890 I2C/DSP research scripts

## Branches

- `ubuntu-24.04` — Ubuntu 24.04 (Noble) ARM64 **Desktop (XFCE)**
- `ubuntu-24.04-gnome` — Ubuntu 24.04 (Noble) ARM64 **GNOME (minimal + LightDM + zram + `GSK_RENDERER=cairo`)**
- `ubuntu-24.04-kde` — Ubuntu 24.04 (Noble) ARM64 **KDE Plasma (minimal + LightDM + zram + GPIO 129 charging)**
- `ubuntu-24.04-server` — Ubuntu 24.04 (Noble) ARM64 **Server** (headless, multi-boot capable alongside XFCE/GNOME/KDE & LineageOS)

*No proprietary firmware blobs (`Tfa9890.cnt`, `WCNSS_*`, `adsp.*`, etc.) are included in this repository.*
