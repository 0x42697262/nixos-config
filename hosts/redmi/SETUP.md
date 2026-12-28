# Redmi Note 12 4G (tapas) as a headless Alpine Linux server

This article explains how to turn a rooted **Xiaomi Redmi Note 12 4G** (`tapas`) whose **display is dead** into a headless Linux server. Alpine Linux runs in a chroot on top of Android's kernel, reachable over SSH and controlled with [scrcpy](https://github.com/Genymobile/scrcpy). On top of that, a rebuilt kernel with container features runs **NixOS** under `systemd-nspawn` (§9, §10). It also covers getting control of the phone back when you can't see or touch the screen.

Everything here was carried out on 2026-12-26 and the results are recorded inline. The NixOS system is the host `redmi` in `~/nixos-config` (`hosts/redmi/*.nix`, documented in `README.md` next to this file). Scripts referenced as `setup/…` are in `hosts/redmi/setup/`.

> **Note:** Commands are prefixed the ArchWiki way. `$` means a normal user and `#` means root. Each code block says **where** it runs: on the **PC**, in an **Android shell** (`adb shell`), in an **Android root shell** (`adb shell su -mm`), or **inside Alpine**.

## Contents

1. [1. Device information](#1-device-information)
2. [2. Concepts](#2-concepts)
3. [3. Prerequisites](#3-prerequisites)
4. [4. Alpine Linux chroot](#4-alpine-linux-chroot)
5. [5. Daily usage](#5-daily-usage)
6. [6. Troubleshooting](#6-troubleshooting)
7. [7. Undoing everything](#7-undoing-everything)
8. [8. Limitations and future work](#8-limitations-and-future-work)
9. [9. Custom kernel (container features)](#9-custom-kernel-container-features)
10. [10. NixOS container](#10-nixos-container)
11. [References](#references)

---

## 1. Device information

| Item | Value | How to read it |
|---|---|---|
| Model | Redmi Note 12 4G, `23021RAAEG` | `adb shell getprop ro.product.model` |
| Codename | `tapas` | `fastboot getvar product` |
| SoC | Qualcomm Snapdragon 685 (SM6225, "bengal"/"khaje" family) | |
| OS | HyperOS `V816.0.7.0.UMGMIXM`, Android 14 | `adb shell getprop ro.build.version.incremental` |
| Kernel | `5.15.123-android13-8-…-ab11501453`: Google's stock **GKI** kernel; the `ab…` suffix is a Google build ID [9] | `adb shell uname -r` |
| RAM | 8 GB (7.6 GiB visible) | `free -m` |
| Storage | 256 GB (`/data` is f2fs, about 227 GiB) | `df -h /data` |
| Slots | A/B (`slot-count: 2`) | `fastboot getvar current-slot` |
| Boot partitions | `boot` (kernel only), `init_boot` (generic ramdisk, Magisk lives here), `vendor_boot` (vendor ramdisk, boot header v4), plus a separate `recovery` [7][8] | `ls /dev/block/bootdevice/by-name/` |
| Bootloader | Unlocked (`unlocked: yes`) | `fastboot getvar unlocked` |
| USB IDs | `2717:ff08` = Android with ADB; `18d1:d00d` = fastboot/fastbootd | `lsusb` |

## 2. Concepts

Short explanations of the pieces this article relies on. Each section links its source.

### 2.1 fastboot and fastbootd

- **fastboot** is the bootloader's flashing mode (*Power + Volume Down*). It can flash partitions and erase `userdata`, but can't read partitions back.
- **fastbootd** is a fastboot server in userspace, running inside recovery (`fastboot reboot fastboot`). On an unlocked phone it supports `fastboot fetch` [6]. On this phone, fetch is limited to `vendor_boot` (the phone answers `Fetch is only allowed on [vendor_boot, vendor_boot_a, vendor_boot_b]`).

### 2.2 Magisk boot scripts

[Magisk](https://github.com/topjohnwu/Magisk) roots the phone by replacing `/init` in the boot ramdisk with `magiskinit` [1]. Its **boot scripts** (`/data/adb/service.d/*.sh`, "late_start service" mode [2][4]) run as root after every boot. Unlike scripts started by Android's `init`, their child processes aren't killed, so they suit long-running services. Alpine starts from one (§4.7).

### 2.3 Android Generic Kernel Image (GKI)

Since Android 12, phones run a Google-built **generic kernel**, and vendor drivers are loadable modules [9]. That means Alpine runs on a standard Linux 5.15 kernel. Its configuration still leaves out some container features (see [§8](#8-limitations-and-future-work)).

## 3. Prerequisites

### 3.1 On the PC

The commands below are for NixOS; any distro with these tools works.

| Tool | Package (nixpkgs) | Used for |
|---|---|---|
| `adb`, `fastboot` | `android-tools` [12] | Everything |
| `magiskboot` | from the Magisk APK [3] | Swapping the kernel in the boot image (§9.6) |
| `gpg` | `gnupg` | Verifying the Alpine download |

PC, open a shell with the tools:

```
$ nix shell nixpkgs#android-tools nixpkgs#gnupg
```

- `nix shell` starts a shell with these packages on `PATH`, without installing them system-wide.

PC, get `magiskboot` from the official Magisk release [5]:

```
$ curl -LO https://github.com/topjohnwu/Magisk/releases/download/v31.1/Magisk-v31.1.apk
$ sha256sum Magisk-v31.1.apk
89cefac0a318afa39fb3880c45c87b036c05bc1ebf02a7a715b7f8d7c26ac6e7  Magisk-v31.1.apk
$ unzip -j Magisk-v31.1.apk lib/x86_64/libmagiskboot.so && mv libmagiskboot.so magiskboot && chmod +x magiskboot
```

- An APK is a zip file. `lib/x86_64/libmagiskboot.so` is a static Linux x86-64 build of `magiskboot` [3], despite the `.so` name.
- `unzip -j` extracts without the folder structure. `chmod +x` makes it executable.

### 3.2 On the phone

This guide starts from a phone you can already reach over ADB with root. How to get there (a dead screen, a forgotten lock, the "Allow USB debugging?" prompt) is out of scope.

- **Bootloader unlocked.** Required for the custom kernel. Check with `fastboot getvar unlocked` [10].
- **Magisk installed** in `init_boot`, with its app set up (Magisk → *Install* → *Direct install* after a wipe, so `/data/adb/magisk` exists). Its boot scripts start Alpine (§2.2).
- **ADB with root.** PC:

  ```
  $ adb shell su -c id
  uid=0(root) gid=0(root) groups=0(root) context=u:r:magisk:s0
  ```

## 4. Alpine Linux chroot

Alpine runs as a **chroot** [21] in `/data/alpine/rootfs`: a folder that Alpine's programs see as `/`. It shares Android's kernel, network and processes. Android stays running underneath (§8.3).

Layout on the phone:

```
/data/alpine/
├── rootfs/            Alpine's "/"
├── bin/
│   ├── alpine-mount   prepare mounts (idempotent)
│   ├── alpine-umount  stop services, undo mounts
│   ├── alpine         open a shell inside Alpine
│   ├── alpine-boot    mount + start OpenRC services (called at boot)
│   ├── android-off    stop Android's framework, Wi-Fi from Alpine (§4.9)
│   └── android-on     the reverse
├── headless           if this file exists, alpine-boot runs android-off at boot
└── boot.log           output of alpine-boot
/data/adb/service.d/alpine.sh   Magisk boot script → alpine-boot
```

### 4.1 Download and verify Alpine

PC [13]:

```
$ base=https://dl-cdn.alpinelinux.org/alpine/latest-stable/releases/aarch64
$ curl -s $base/latest-releases.yaml | grep -A8 'flavor: alpine-minirootfs' | grep -E 'file|sha256'
  file: alpine-minirootfs-3.25.1-aarch64.tar.gz
  sha256: ec3045bc27d4fdb0a6f4405f7f8a71058477832225c03f853f062e949d442964
$ f=alpine-minirootfs-3.25.1-aarch64.tar.gz
$ curl -O $base/$f -O $base/$f.sha256 -O $base/$f.asc
$ sha256sum -c $f.sha256
alpine-minirootfs-3.25.1-aarch64.tar.gz: OK
$ curl -O https://alpinelinux.org/keys/ncopa.asc
$ gpg --import ncopa.asc && gpg --verify $f.asc $f
gpg: Good signature from "Natanael Copa <ncopa@alpinelinux.org>"
Primary key fingerprint: 0482 D840 22F5 2DF1 C4E7  CD43 293A CD09 07D9 495A
```

- **minirootfs** is Alpine's smallest base system (4 MB), made for chroots and containers. **aarch64** is the phone's CPU architecture (`getprop ro.product.cpu.abi` → `arm64-v8a`).
- `sha256sum -c` checks the download against the official checksum. `gpg --verify` checks the release manager's signature. Compare the fingerprint with the one on the downloads page [13].

### 4.2 Unpack on the phone

PC:

```
$ adb push alpine-minirootfs-3.25.1-aarch64.tar.gz setup/phone/alpine-bin /data/local/tmp/
$ adb shell su -mm
```

Android root shell:

```
# mkdir -p /data/alpine/rootfs /data/alpine/bin
# tar -xzpf /data/local/tmp/alpine-minirootfs-3.25.1-aarch64.tar.gz -C /data/alpine/rootfs
# cp /data/local/tmp/alpine-bin/* /data/alpine/bin/ && chmod 755 /data/alpine/bin/*
# rm -rf /data/local/tmp/alpine-bin /data/local/tmp/alpine-minirootfs-*.tar.gz
# cat /data/alpine/rootfs/etc/alpine-release
3.25.1
```

- `su -mm` (`--mount-master`) gives a root shell in Android's **global** mount namespace [22], so mounts made there are visible to every process, including the boot script.
- `tar -x` extracts, `-z` un-gzips, `-p` keeps file permissions, `-f` names the archive, `-C` sets the target folder.
- The archive goes under `/data` because that's the big, writable partition. `/data/local/tmp` is the folder `adb push` can write to.

### 4.3 The mount script

`setup/phone/alpine-bin/alpine-mount` prepares the chroot. The key lines:

```
mount -o bind "$R" "$R"
mount -o remount,bind,suid,dev,exec "$R"
```

- Android mounts `/data` with `nosuid,nodev` (check: `mount | grep ' /data '`). With those flags, `doas` and `ping` (setuid programs) break inside Alpine. Bind-mounting the Alpine folder onto itself creates a separate mount whose flags can be changed [20].

```
mount -t proc proc "$R/proc"
mount -o bind /sys "$R/sys"
mount -o bind /dev "$R/dev"
mount -o bind /dev/pts "$R/dev/pts"
mount -t tmpfs -o mode=1777,nosuid,nodev shm "$R/dev/shm"
mount -t tmpfs -o mode=1777,nosuid,nodev tmp "$R/tmp"
mount -t tmpfs -o mode=0755,nosuid,nodev run "$R/run"
```

- These give Alpine's programs the kernel interfaces they expect: process info (`/proc`), devices (`/dev`, `/sys`), terminals (`/dev/pts`) and in-memory scratch folders (`/dev/shm`, `/tmp`, `/run`).
- `alpine-mount` also binds `/sys/fs/cgroup` (cgroup v2) separately, because a bind of `/sys` doesn't include it. The NixOS container needs it (§10.4).
- `/run` is wiped at every mount, which matches how a normal Linux system behaves after a boot.

```
mount -o bind /data/media/0 "$R/mnt/sdcard"
```

- Android's shared storage (Download, DCIM, …) shows up at `/mnt/sdcard` inside Alpine.

```
mkdir -p "$R/run/openrc"; touch "$R/run/openrc/softlevel"
```

- OpenRC needs this state file to run services when it isn't the system's first process (PID 1) [16].

Every mount is guarded by `mountpoint -q`, so running the script twice is safe.

### 4.4 First configuration

Android root shell, first, set DNS and the hostname files. Android has no `/etc/resolv.conf` to share, so name servers are set directly:

```
# R=/data/alpine/rootfs
# printf 'nameserver 1.1.1.1\nnameserver 9.9.9.9\n' > $R/etc/resolv.conf
# printf '127.0.0.1\tlocalhost\n::1\t\tlocalhost\n127.0.1.1\tredmi\n' > $R/etc/hosts
# echo redmi > $R/etc/hostname
# /data/alpine/bin/alpine
```

- `alpine` (without arguments) runs `alpine-mount`, then opens a root login shell inside Alpine with a clean environment (`env -i`), so Android's variables don't leak in.

Inside Alpine (as root), install the base system [14][17]:

```
# apk update
# apk upgrade
# apk add openrc openssh doas neovim fish bash coreutils findutils grep sed gawk util-linux \
          curl ca-certificates tzdata htop tmux git less man-pages mandoc
```

- `apk update` downloads the package index, `apk upgrade` updates what's installed, `apk add` installs packages [14][23].
- `coreutils findutils grep sed gawk util-linux` replace BusyBox's minimal tools with the GNU versions most guides assume.
- Result here: 124 packages, 97 MiB. Neovim 0.12.2.

Locale. Alpine's C library (musl) is always UTF-8, but programs such as `btop` check the `LANG` variable and refuse to start without it (`ERROR: No UTF-8 locale detected!`). Set it for POSIX shells and fish (`setup/alpine/etc/profile.d/locale.sh`, `setup/alpine/etc/fish/conf.d/locale.fish`):

```
# echo 'export LANG=C.UTF-8' > /etc/profile.d/locale.sh
# echo 'set -gx LANG C.UTF-8' > /etc/fish/conf.d/locale.fish
```

- Login shells read `/etc/profile.d/*.sh` (`sh`, `bash`) and `/etc/fish/conf.d/*.fish` (fish). Log out and back in to pick it up.

Time zone: replace `<Area/City>` with yours, for example `Asia/Tokyo`. The phone's own setting: `adb shell getprop persist.sys.timezone`.

```
# ln -sf /usr/share/zoneinfo/<Area/City> /etc/localtime
# echo <Area/City> > /etc/timezone
```

### 4.5 User account and doas

Inside Alpine (as root):

```
# adduser -D -s /usr/bin/fish chicken
# addgroup chicken wheel
# echo 'chicken:*' | chpasswd -e
# mkdir -p /etc/doas.d
# echo 'permit nopass :wheel' > /etc/doas.d/wheel.conf
# chmod 0400 /etc/doas.d/wheel.conf
# doas -C /etc/doas.d/wheel.conf -u root true && echo OK
```

- `adduser -D` creates the user without a password prompt. `-s` sets the login shell. Replace `chicken` with your username.
- `addgroup chicken wheel` adds the user to `wheel`, the admin group.
- `chpasswd -e` sets an already-encrypted password. `*` means "no password works", but **unlike** the default `!` it doesn't lock the account. OpenSSH refuses key logins for locked accounts [19].
- `doas` is Alpine's small `sudo` replacement [15]. `permit nopass :wheel` lets `wheel` members run commands as root without a password; drop `nopass` once you've set a password with `passwd`. `doas -C` checks the config file for errors [18].

### 4.6 SSH

PC, make a key for the phone:

```
$ ssh-keygen -t ed25519 -N '' -C redmi-alpine -f ~/.ssh/redmi_ed25519
```

- `-N ''` means no passphrase (convenient for a home server; add one if you prefer). `-f` sets the file name [19].

Inside Alpine (as root): install the key, allow key login only, and enable the service:

```
# install -d -m 700 -o chicken -g chicken /home/chicken/.ssh
# vi /home/chicken/.ssh/authorized_keys          # paste the contents of ~/.ssh/redmi_ed25519.pub
# chown chicken:chicken /home/chicken/.ssh/authorized_keys; chmod 600 /home/chicken/.ssh/authorized_keys
# grep -q '^Include /etc/ssh/sshd_config.d' /etc/ssh/sshd_config || sed -i '1i Include /etc/ssh/sshd_config.d/*.conf' /etc/ssh/sshd_config
# mkdir -p /etc/ssh/sshd_config.d
# printf '%s\n' 'PasswordAuthentication no' 'KbdInteractiveAuthentication no' 'PermitRootLogin no' 'AllowTcpForwarding yes' > /etc/ssh/sshd_config.d/10-redmi.conf
# rc-update add sshd default
```

- `sshd_config.d/*.conf` drop-ins keep your changes apart from the package's main config [17]. sshd uses the **first** value it reads for each option, so the `Include` at the top makes the drop-in win over the main file. The first 3 options turn off password login and root login [18].
- `AllowTcpForwarding yes` overrides Alpine's default `no`. It's needed for `ssh -L`/`-R` tunnels and for waypipe (§4.10): with `no`, OpenSSH also refuses remote **Unix-socket** forwards, even though `AllowStreamLocalForwarding` is `yes`.
- `rc-update add sshd default` adds `sshd` to OpenRC's default runlevel, the set of services `alpine-boot` starts [16].
- `sshd -t` (config test) reports `no hostkeys available` until the first start, when the service creates the host keys. That's expected.

### 4.7 Start at boot

Android root shell:

```
# mkdir -p /data/adb/service.d
# cp /data/local/tmp/alpine.sh /data/adb/service.d/alpine.sh      # from setup/phone/magisk-service.d/
# chmod 0755 /data/adb/service.d/alpine.sh
```

- Magisk runs every executable `*.sh` in `/data/adb/service.d/` as root after boot [2][4]. `alpine.sh` calls `/data/alpine/bin/alpine-boot`, which mounts Alpine and runs `openrc default` inside it.

> **Note:** If boot scripts don't run, `/data/adb/magisk` is probably empty (§3.2). Check with `adb shell su -c 'logcat -d | grep Magisk'`: you should see `post-fs-data` **and** `late_start service` lines.

PC, verify after a reboot (expected output from this phone):

```
$ adb reboot
$ adb wait-for-device; sleep 60
$ adb shell su -c 'tail -n 4 /data/alpine/boot.log'
 * Caching service dependencies ... [ ok ]
 * Starting sshd ... [ ok ]
openrc exit=0
$ adb forward tcp:2222 tcp:22
$ ssh -i ~/.ssh/redmi_ed25519 -p 2222 chicken@127.0.0.1
```

- `adb forward tcp:2222 tcp:22` sends connections to port 2222 on the PC through the USB cable to port 22 on the phone [11]. Re-run it after every reconnect.
- Over Wi-Fi, connect to the phone's address directly: `adb shell ip -4 addr show wlan0`.
- `setup/host/ssh_config.snippet` adds `ssh redmi` and `ssh redmi-wifi` shortcuts.

### 4.8 Battery charge cap

A phone charging around the clock sits at 100%, which wears the battery and can make it swell. This phone's Qualcomm charger driver has a switch that cuts the charger input while the cable stays plugged in:

| File | Meaning |
|---|---|
| `/sys/class/power_supply/battery/capacity` | Battery level in percent (read-only) |
| `/sys/class/power_supply/battery/status` | `Charging`, `Discharging`, `Full`, … |
| `/sys/class/qcom-battery/input_suspend` | `1` = charger input off (phone runs from the battery), `0` = normal charging |

> **Note:** `battery/charge_control_limit` also exists, but it's a thermal throttling level, not a percentage limit. Other phones name the switch differently (`input_suspend`, `charging_enabled`, `battery_charging_enabled`). Look around with `ls /sys/class/power_supply/*/ /sys/class/qcom-battery/`.

The service `battery-cap` (files in `setup/alpine/`) checks once a minute: at **80%** or more it writes `1`, and at **60%** or less it writes `0`. The 20-point gap keeps it from switching back and forth constantly. Its stop step writes `0`, so stopping the service never leaves the charger cut.

| File (in `setup/alpine/`) | Installed as | Purpose |
|---|---|---|
| `usr/local/sbin/battery-cap` | `/usr/local/sbin/battery-cap` | The check loop (POSIX `sh`) |
| `etc/conf.d/battery-cap` | `/etc/conf.d/battery-cap` | `STOP_AT`, `START_AT`, `INTERVAL` |
| `etc/init.d/battery-cap` | `/etc/init.d/battery-cap` | OpenRC service script [16] |

PC, install it into Alpine over SSH:

```
$ tar -C setup/alpine -cf - usr etc | ssh redmi 'doas tar -C / -xf - --no-same-owner'
$ ssh redmi 'doas chown root:root /usr/local/sbin/battery-cap /etc/init.d/battery-cap /etc/conf.d/battery-cap'
$ ssh redmi 'doas rc-update add battery-cap default; doas rc-service battery-cap start'
```

- `tar -cf -` packs the files to standard output, and `ssh … tar -xf -` unpacks them on the phone. `--no-same-owner` skips your PC's file ownership, and `chown` then sets `root`.
- In the OpenRC script, `command_background=yes` and `pidfile` let OpenRC run the loop as a background service. `output_log` sends its messages to `/var/log/battery-cap.log` [16].

Test it by setting the cap below the current level (here 41%), then restoring it. Inside Alpine:

```
$ doas sed -i 's/^STOP_AT=.*/STOP_AT=40/; s/^START_AT=.*/START_AT=30/' /etc/conf.d/battery-cap
$ doas rc-service battery-cap restart; sleep 5; cat /sys/class/power_supply/battery/status
Discharging
$ doas sed -i 's/^STOP_AT=.*/STOP_AT=80/; s/^START_AT=.*/START_AT=60/' /etc/conf.d/battery-cap
$ doas rc-service battery-cap restart; cat /sys/class/power_supply/battery/status
Charging
$ doas tail /var/log/battery-cap.log
2026-12-26 11:13:22 battery 41% >= 40%: charging paused
```

> **Note:** `input_suspend` goes back to `0` when the phone reboots, so charging never stays off by accident. The service sets it again once Alpine starts.

### 4.9 Headless mode (Android framework off)

Up to this point Android runs in full beside Alpine: home screen, Google services, about 2 GB of RAM. Headless mode stops Android's **framework** and keeps only the kernel, Android's `init`, hardware services, `adbd` and Magisk. Alpine then runs Wi-Fi itself.

Measured on this phone (`MemAvailable` in `/proc/meminfo`):

| | Android running | Headless |
|---|---|---|
| Free memory | 5.25–5.49 GB | **7.06 GB** |
| Android apps (`com.*` processes) | dozens | **0** |
| ADB, root, SSH over USB | yes | yes |
| SSH over Wi-Fi | yes (Android's Wi-Fi) | yes (Alpine's Wi-Fi) |
| scrcpy | yes | **no**: there's no Android screen to show. Run `android-on` when you need it. |

#### What `stop` does

Android root shell:

```
# stop
```

- With no arguments, Android's `stop` stops `netd`, `surfaceflinger`, `audioserver` and `zygote` [25]. `zygote` is the parent of every app and of `system_server`, so the whole app layer goes with it. Android's Wi-Fi software (`wpa_supplicant`) stopped too, and the Wi-Fi link dropped.
- `start` with no arguments starts them again [25][26].
- The Wi-Fi **driver** (kernel module `wlan`) stays loaded, so `wlan0` keeps existing and Alpine's own `wpa_supplicant` can drive it through the standard `nl80211` interface [27].

#### Step 1: Wi-Fi tools and the saved network

Inside Alpine (with Android still running, so there's internet):

```
$ doas apk add wpa_supplicant iproute2 iw
```

PC, copy Android's saved network into Alpine (`setup/phone/wifi-import.sh`):

```
$ adb push setup/phone/wifi-import.sh /data/local/tmp/
$ adb shell su -c 'sh /data/local/tmp/wifi-import.sh JP'
written: /data/alpine/rootfs/etc/wpa_supplicant/wpa_supplicant.conf (mode 600), security: WPA-PSK, country: JP
fixed MAC written to /data/alpine/rootfs/etc/conf.d/wifi
$ adb shell su -c rm /data/local/tmp/wifi-import.sh
```

- Android keeps saved networks in plain-text XML: `/data/misc/apexdata/com.android.wifi/WifiConfigStore.xml` (root only). The script reads `SSID`, `PreSharedKey` and `ConfigKey` (which ends in the security type, for example `WPA_PSK`), decodes XML escapes such as `&quot;`, and writes a `network={…}` block for `wpa_supplicant` [28]. It prints lengths only, never the name or password.
- It also copies Android's saved per-network random MAC (`RandomizedMacAddress`) into `/etc/conf.d/wifi`. That's needed because of MAC randomization, below.
- **Wi-Fi country:** pass your 2-letter country code (`JP` above), set `WIFI_COUNTRY`, or answer the prompt when run in a terminal. It sets the regulatory domain: which channels and transmit power are allowed, and it should match where the phone is. Without one, Linux uses the cautious "world" domain: common channels (2.4 GHz 1–11, 5 GHz 36–48) work, while 12/13 and some 5 GHz radar (DFS) channels may not.
- The script prints the security type and country only, never the network name or password.
- Run the script only **after** installing the files from Step 2, so `/etc/conf.d/wifi` and its `MAC=` line exist. Rerun it whenever you change Wi-Fi networks in Android.

> **Note:** **Why a fixed MAC.** This network's `MacRandomizationSetting` is `3` (automatic), and Android sometimes connects with a fresh random MAC instead of the saved one [29]. Routers hand out addresses by MAC, so the phone's address changed (`.111` → `.112`) after Android had run. The `wifi` service always sets the saved MAC, so headless mode always gets the same address.

#### Step 2: the `wifi` service and the switches

| File (in `setup/`) | Installed as | Purpose |
|---|---|---|
| `alpine/etc/init.d/wifi` | `/etc/init.d/wifi` (Alpine) | OpenRC service: routing reset, fixed MAC, `wpa_supplicant`, DHCP |
| `alpine/etc/conf.d/wifi` | `/etc/conf.d/wifi` (Alpine) | `IFACE`, `WPA_CONF`, `MAC` |
| `phone/alpine-bin/android-off` | `/data/alpine/bin/android-off` | `stop`, then `rc-service wifi start` in Alpine, then the wakelock (Step 5) |
| `phone/alpine-bin/android-on` | `/data/alpine/bin/android-on` | `rc-service wifi stop` in Alpine, release the wakelock, then `start` |

What `rc-service wifi start` runs, step by step:

```
ip rule flush
ip rule add pref 32766 lookup main
ip rule add pref 32767 lookup default
```

- Android doesn't route through the normal `main` table. `netd` installs about 17 **policy rules** that send traffic to per-network tables [30]. With `netd` stopped, those rules point nowhere. Flushing them and re-adding the 2 standard Linux rules goes back to plain routing (`ip rule` keeps the built-in `local` rule at priority 0). Same for IPv6 with `ip -6 rule`.

```
ip link set wlan0 down; ip link set wlan0 address $MAC; ip link set wlan0 up
wpa_supplicant -B -i wlan0 -D nl80211 -c /etc/wpa_supplicant/wpa_supplicant.conf -P /run/wpa_supplicant.wlan0.pid
udhcpc -i wlan0 -b -p /run/udhcpc.wlan0.pid -x hostname:redmi
( sleep 10; iw dev wlan0 set power_save off ) &
```

- The MAC can only be changed while the interface is down.
- `wpa_supplicant` connects to the network: `-B` runs it in the background, `-D nl80211` selects the standard Linux Wi-Fi interface, `-P` writes a PID file for `stop()` [27].
- `udhcpc` is BusyBox's DHCP client [31]. `-b` keeps trying in the background and renews the lease. Its default script (`/usr/share/udhcpc/default.script`) sets the address, the default route and `/etc/resolv.conf` from the router's answer. `-x hostname:redmi` tells the router the device name.
- `iw dev wlan0 set power_save off` turns off Wi-Fi power saving, in which the Wi-Fi chip sleeps between the router's beacons and delays incoming packets [56]. It runs 10 seconds later, once `wpa_supplicant` is connected. Check with `doas iw dev wlan0 get power_save` (expected: `Power save: off`).

PC, install:

```
$ tar -C setup/alpine -cf - etc/init.d/wifi etc/conf.d/wifi | ssh redmi 'doas tar -C / -xf - --no-same-owner'
$ ssh redmi 'doas chown root:root /etc/init.d/wifi /etc/conf.d/wifi'
$ adb push setup/phone/alpine-bin/android-off setup/phone/alpine-bin/android-on /data/local/tmp/
$ adb shell su -c 'cp /data/local/tmp/android-o* /data/alpine/bin/ && chmod 755 /data/alpine/bin/android-o* && rm /data/local/tmp/android-o*'
```

Then run Step 1's `wifi-import.sh` (it fills in `MAC=`).

> **Warning:** Don't add `wifi` to a runlevel. While Android runs, its own `wpa_supplicant` and `netd` own `wlan0`. Only `android-off` starts Alpine's.

#### Step 3: switch manually

PC (run these over **USB**: switching changes who owns Wi-Fi, so Wi-Fi SSH drops for a moment):

```
$ adb shell su -mm -c /data/alpine/bin/android-off
 * Starting Wi-Fi on wlan0 ...Successfully initialized wpa_supplicant
udhcpc: lease of 192.168.254.111 obtained from 192.168.254.254, lease time 604800
$ adb shell su -mm -c /data/alpine/bin/android-on
```

#### Step 4: headless at every boot

Android root shell:

```
# touch /data/alpine/headless
```

- `alpine-boot` (the version in `setup/phone/alpine-bin/`) checks for this file after starting Alpine's services. If it's there, it waits for `sys.boot_completed=1`, waits 20 more seconds for Android's own boot-complete jobs (USB setup, Magisk's boot-complete stage), then runs `android-off`. Delete the file to keep Android at boot.

Verified on this phone after `adb reboot`:

| Time after reboot | State |
|---|---|
| about 50 s | ADB up |
| about 70 s | SSH over Wi-Fi up (still Android's Wi-Fi) |
| about 2 min | `android-off` done: 0 apps, 7.06 GB free, Alpine's Wi-Fi on `192.168.254.111`, internet OK |

#### Step 5: keep the phone awake (wakelock)

Android puts the whole phone into **suspend** (CPUs stopped) whenever nothing holds a **wakelock**. Normally the framework holds one while it's busy; in headless mode nothing does, so Android's suspend service (`android.system.suspend-service`, which keeps running) suspends the phone after every short idle moment. Each wakeup (a network packet, a timer) costs time.

Symptoms before the fix, all measured on this phone:

| | Suspended | Awake (wakelock held) |
|---|---|---|
| Suspends | 24 in 28 s; 45,842 since boot (2.4 days) | 0 |
| LAN ping to the phone | 214 ms average, up to 650 ms | 4.4 ms average |
| SSH login (NixOS) | 5 to 15 s | 0.67 s |
| Shell loop (CPU-bound) | 180 s wall for 21 s of CPU | 12.8 s wall for 12.6 s of CPU |
| One `gcc -O2` compile | 388 to 694 s | 5.0 s |
| Cloudflare Tunnel | Connections time out (`timeout: no recent network activity`), visitors get `502 Bad Gateway` | Stable |

The fix is one line at the end of `android-off`:

```
echo redmi-server > /sys/power/wake_lock
```

- Writing a name to `/sys/power/wake_lock` creates a kernel wakelock with that name; while it exists, the kernel refuses to suspend [55]. `android-on` writes the same name to `/sys/power/wake_unlock` before restarting Android, so Android's normal sleep behavior returns.
- Check: `cat /sys/power/wake_lock` lists `redmi-server`, and `/sys/power/suspend_stats/success` stops increasing [55].
- Cost: the CPUs idle instead of suspending. On the charger that's a little more power and heat; the battery cap (§4.8) is unaffected.

> **Note:** The suspends are invisible to most tools. `top` shows idle CPUs and `/proc/stat` shows idle time, while processes count as running. The giveaways are the counter `/sys/power/suspend_stats/success` climbing every second, and wall-clock time far exceeding CPU time (`time` reports `CPU 2%` for a CPU-bound job).

### 4.10 GUI apps on the PC (waypipe)

The phone's panel is dead, but Wayland apps running in Alpine can open as windows on the PC's desktop. **waypipe** carries the Wayland protocol over an SSH connection [32]. This works in headless mode too: no Android screen is involved.

Inside Alpine:

```
$ doas apk add waypipe foot font-dejavu
```

- `waypipe` is the phone side. `foot` (a small Wayland terminal) and a font make a good first test app.

Wayland programs keep their sockets in `$XDG_RUNTIME_DIR`. A login manager (elogind, `pam_rundir`) normally creates it, and this chroot has none. So it's set at login (`setup/alpine/etc/profile.d/xdg-runtime.sh`, `setup/alpine/etc/fish/conf.d/xdg-runtime.fish`):

```
if [ -z "$XDG_RUNTIME_DIR" ]; then
	XDG_RUNTIME_DIR=/tmp/runtime-$(id -u)
	mkdir -p -m 0700 "$XDG_RUNTIME_DIR"
	export XDG_RUNTIME_DIR
fi
```

- `/tmp` is a tmpfs, so the directory is recreated empty after every Alpine start. `0700` keeps other users out, which is what Wayland expects.

PC (a Wayland session, with waypipe installed: `nix shell nixpkgs#waypipe`):

```
$ waypipe --no-gpu ssh redmi foot
```

- `waypipe ssh` starts `waypipe server` on the phone through SSH and links it to your local Wayland session over a forwarded Unix socket [32]. That's why the server needs `AllowTcpForwarding yes` (§4.6).
- `--no-gpu` sends frames as plain shared memory. **It's required here:** without it, waypipe tries to load Vulkan for GPU buffers, fails (`Failed to load Vulkan library: libvulkan.so.1`), and the app dies.
- Why the GPU isn't usable: `/dev/dri/card0` and `renderD128` belong to `msm_drm` with `qcom,sde-kms`, Qualcomm's **display** driver, which can't render. The GPU (`Adreno610v2`, from `/sys/class/kgsl/kgsl-3d0/gpu_model`) sits behind `/dev/kgsl-3d0`, Android's own GPU driver (kgsl). Alpine's Mesa Vulkan driver for Adreno (turnip, package `mesa-vulkan-freedreno`) only supports the upstream `msm` GPU driver: `vulkaninfo` reports `Failed to detect any valid GPUs`. So rendering on the phone is software-only (Mesa `llvmpipe`) [33].
- Any Wayland app works the same way: `waypipe --no-gpu ssh redmi <app>`. X11-only apps need `ssh -X` instead.

Tested: `foot` opened as a window on a KDE Plasma (Wayland) desktop. waypipe 0.11.3 on the phone and 0.11.0 on the PC.

## 5. Daily usage

| Task | Command (where) |
|---|---|
| SSH over USB | `adb forward tcp:2222 tcp:22 && ssh redmi` (PC) |
| SSH over Wi-Fi | `ssh redmi-wifi` (PC) |
| Root shell in Alpine without SSH | `adb shell su -mm -c /data/alpine/bin/alpine` (PC) |
| Run one command in Alpine | `adb shell su -mm -c "/data/alpine/bin/alpine chicken 'uname -a'"` (PC) |
| Become root inside Alpine | `doas -s` (Alpine) |
| Install a package | `doas apk add <pkg>` (Alpine) |
| Update Alpine | `doas apk update && doas apk upgrade` (Alpine) |
| Start/stop a service now | `doas rc-service <name> start` / `stop` (Alpine) |
| Start a service at boot | `doas rc-update add <name> default` (Alpine) |
| Stop Alpine | `adb shell su -mm -c /data/alpine/bin/alpine-umount` (PC) |
| Switch Android off / on now | `adb shell su -mm -c /data/alpine/bin/android-off` / `android-on` (PC, over USB) |
| Headless at boot on / off | `adb shell su -c touch /data/alpine/headless` / `rm /data/alpine/headless` (PC) |
| Wi-Fi status in headless mode | `doas rc-service wifi status; ip -4 addr show wlan0` (Alpine) |
| GUI app from the phone on the PC | `waypipe --no-gpu ssh redmi <app>` (PC) |
| SSH into NixOS | `ssh -i ~/.ssh/redmi_ed25519 -p 2200 chicken@<phone IP>` (PC) |
| NixOS container start/stop/status | `doas rc-service nixos start` / `stop` / `status` (Alpine) |
| NixOS console log | `doas tail /var/log/nixos-container.log` (Alpine) |
| Deploy NixOS changes | `nixos-rebuild switch --flake ~/nixos-config#redmi --target-host redmi-nixos --build-host redmi-nixos --sudo` (PC) |
| FileBrowser Quantum web UI | `https://files.<domain>` (email code). Fallback: `ssh -N -L 8080:localhost:8080 redmi-nixos`, then `http://localhost:8080`, user `chicken`, password: `ssh redmi-nixos sudo cat /var/lib/filebrowser-quantum/admin.env` |
| copyparty web UI | `https://cp.<domain>` (email code), or `ssh -N -L 3923:localhost:3923 redmi-nixos`, then `http://localhost:3923`; password only: `ssh redmi-nixos sudo cat /var/lib/copyparty/accounts.conf` |
| Give someone Quantum folders | `ssh redmi-nixos sudo quantum-grant <email>` (after their first login), `--admin` for full access |
| File services status | `systemctl status copyparty filebrowser-quantum cloudflared-tunnel` (NixOS) |
| Battery and storage health | `ssh redmi-nixos sudo phone-health` (PC; without `sudo` all but the akon-sync backup age); explained in `README.md` |
| akon-sync status, invite, backup now | `systemctl status akon-sync`; `sudo akon-sync-invite`; `sudo systemctl start akon-sync-backup` (NixOS); details in §10.11 |
| Battery state and cap log | `cat /sys/class/power_supply/battery/{capacity,status}; doas tail /var/log/battery-cap.log` (Alpine) |
| Change the charge cap | Edit `/etc/conf.d/battery-cap`, then `doas rc-service battery-cap restart` (Alpine) |

## 6. Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| Boot script (`service.d`) never runs | `/data/adb/magisk` is empty after a wipe | Magisk → *Install* → *Direct install* (§3.2) |
| Mounts appear twice in `mount` | Android's mount propagation (shared subtrees) shows the same mount in 2 namespaces [20] | Harmless |
| `hostname` says `localhost` inside Alpine | Alpine shares Android's hostname (no separate UTS namespace) | Cosmetic. `/etc/hostname` and `/etc/hosts` are still used by programs |
| OpenRC warns `needs non existent service 'dev'` | Hardware-setup services in Alpine's `sysinit` level that don't apply to a chroot | Harmless |
| `ssh redmi 'set -e; …'` fails with `set: --erase: option requires an argument` | The login shell is **fish**, which runs the remote command and doesn't understand POSIX `sh` syntax | Wrap POSIX commands: `ssh redmi "sh -c '…'"` |
| waypipe: `remote port forwarding failed for listen path /tmp/waypipe-server-….sock` | Alpine's `AllowTcpForwarding no` also blocks remote Unix-socket forwards. The server log says `… but the request was denied` | `AllowTcpForwarding yes` in `/etc/ssh/sshd_config.d/10-redmi.conf`, then `doas rc-service sshd reload` (§4.6) |
| waypipe/foot: `Received degenerate damage rectangle`, `text-input::done() received on seat that isn't focusing` | Zero-size redraw hints and an input-method message | Harmless |
| `apk`: `Failed to open apk database: Resource temporarily unavailable` | Another `apk` is running (for example in a second SSH session) | Wait for it to finish |
| `ssh redmi-nixos 'X=1; …'`: `fish: Unsupported use of '='` | The NixOS login shell is fish (`myProfiles.server`) | `ssh redmi-nixos 'bash -s' < script.sh` |
| `nixos-rebuild --flake .#redmi`: a new file in `hosts/redmi/` isn't picked up | Flakes only see files tracked by git | `git add hosts/redmi` |
| copyparty: a changed `copyparty.conf` doesn't take effect after a deploy | Only the config file changed, not the service unit | `restartTriggers` in `copyparty.nix` (§10.7), or `sudo systemctl restart copyparty` |
| FileBrowser Quantum won't start: `cannot unmarshal … Settings.Server` or `unknown field "adminPassword"` | Config written in the version-2 layout from the current docs; nixpkgs has 1.5.2 | Use the 1.5.2 layout (§10.8) |
| copyparty or Quantum: `connection refused` from another device | Both listen on `127.0.0.1` only, by design | Cloudflare hostname (§10.9) or SSH tunnel (§10.7) |
| `cloudflared-tunnel`: `243/CREDENTIALS`, `Failed to set up credentials: Permission denied` | `LoadCredential=` needs a private mount the container doesn't allow | Token file owned by the `cloudflared` account (§10.9) |
| Quantum: a source is missing for an existing account after a rename | Renamed or removed sources are dropped from existing accounts | Grant it again (§10.8) |
| Quantum: a new family member sees no folders | Deny by default | `sudo quantum-grant <email>` or User Management (§10.8) |
| Quantum: saving a user fails with `scope folder does not exist` | `Personal` needs `/srv/storage/users/<email>` first | Create the folder, or use `quantum-grant` (§10.8) |
| Quantum: access is correct but the sidebar doesn't show a source | Sidebar links are a separate per-user list | Pencil icon next to **Links** (§10.8) |
| After a reboot: Cloudflare `Error 1033`, and `Unit cloudflared-tunnel.service could not be found` (also Quantum and copyparty missing) | The container booted an old system: `/sbin/init` pointed at the install-time system instead of the profile | Re-link `/sbin/init` to the profile (§10.3) and `rc-service nixos restart`; right away: `sudo /nix/var/nix/profiles/system/bin/switch-to-configuration switch` |
| Phone unreachable at its usual IP after a reboot | DHCP gave it a different address | Use the router's name `redmi` or check the router's client list; `adb shell ip -4 addr show wlan0` over USB |
| Everything slow: SSH logins take seconds, LAN ping hundreds of ms, compiles take minutes, Cloudflare `502 Bad Gateway` | The phone keeps suspending: no wakelock in headless mode. `cat /sys/power/suspend_stats/success` rises every few seconds | `echo redmi-server > /sys/power/wake_lock` (Android root); permanent via `android-off` (§4.9 Step 5) |
| `cloudflared`: `timeout: no recent network activity`, `failed to accept QUIC stream` | Delayed packets (suspend, Wi-Fi power saving) exceed QUIC's idle timeout | Wakelock (§4.9 Step 5), Wi-Fi power saving off (§4.9 Step 2), `--protocol http2` (§10.9) |
| copyparty log lines appear minutes late | Python buffers output to the journal | `PYTHONUNBUFFERED = "1"` (§10.7) |
| A shell heredoc containing Markdown runs parts of it as commands | Inner `<<'EOF'` blocks end the outer heredoc early | Write such files with an editor or a different delimiter, never nested `EOF` |
| `systemd-nspawn`: `Failed to open system bus: No such file or directory` | nspawn tries to register with the host's systemd over D-Bus | `--register=no --keep-unit` (§10.4) |
| `systemd-nspawn`: `Failed to determine supported controllers` | `/sys/fs/cgroup` (cgroup v2) isn't visible in Alpine | Bind it in `alpine-mount` (§10.4) |
| NixOS `degraded`, `systemd-machine-id-commit.service` failed | No `/etc/machine-id` in the container root, so a temporary one was mounted | The `nixos` service writes one (§10.4) |
| NixOS: `Unit sshd.service could not be found` | NixOS 26.11 starts sshd on demand through `sshd.socket` | `systemctl status sshd.socket` |
| `nsenter -t <pid> -m …`: `failed to execute /run/current-system/sw/bin/sh` | `nsenter` keeps the caller's root directory | Add `-r -w` |
| `unshare --user` in Alpine: `Operation not permitted`, even as root | Linux refuses user namespaces inside a chroot [40] | Not fixed yet. Affects the NixOS container too (§9.6): Firefox runs with a reduced sandbox, Nix needs `sandbox = false` |
| `firefox`: `Error: no DISPLAY environment variable specified` | No display on the phone | `waypipe --no-gpu ssh redmi-nixos firefox` from the PC (§10.6) |
| `nixos-rebuild`: `cannot set loopback interface flags: Operation not permitted` | Nix's build sandbox needs user namespaces | `--option sandbox false` on the first rebuild; `nix.settings.sandbox = false` after (§10.6) |
| Kernel module check: 12,260 CRC mismatches | An option changed a KMI structure (`SYSVIPC`, `CGROUP_PIDS`, `BRIDGE_NETFILTER`) | Leave those 3 off (§9.5) |
| `curl` of a googlesource `+archive` tarball stops at about 220 MB (exit 56) | The server drops large archive downloads | Sparse partial clone (§9.2) |
| `btop`: `ERROR: No UTF-8 locale detected!` | `LANG` isn't set | `LANG=C.UTF-8` (§4.4) |
| `ssh redmi`: `Connection refused` on port 2222 | The USB port forward disappears when the phone reboots or reconnects | `adb forward tcp:2222 tcp:22` |
| `wpa_supplicant` prints its help text and exits | Alpine's build has no debug-file support, so `-f <logfile>` is rejected | Leave out `-f` |
| Starting an Alpine service runs "Checking local filesystems", "Remounting filesystems" | Its `depend()` has `need localmount`, which pulls in boot-time filesystem services meant for a real system | Remove that dependency for chroot-only services |
| The phone's Wi-Fi address changes after Android has run | Android's MAC randomization picked a new random MAC [29] | Fixed `MAC=` in `/etc/conf.d/wifi` (§4.9) |
| `nl80211: kernel reports: Match already configured` in the Wi-Fi log | A frame-filter registration left over from Android's Wi-Fi service | Harmless |
| `pkill -f <pattern>` in a script kills the script itself | The script's own command line contains the pattern | Use `pkill -x <name>` or match a narrower pattern |

## 7. Undoing everything

Android root shell, remove Alpine:

```
# /data/alpine/bin/alpine-umount
# rm /data/adb/service.d/alpine.sh
# rm -rf /data/alpine
```

> **Warning:** Always run `alpine-umount` **before** `rm -rf /data/alpine`. While it's mounted, `/data/alpine/rootfs/mnt/sdcard` is your shared storage and `dev`/`sys` are the live system, and `rm -rf` would delete through those mounts.

Restore any partition from the backup (§9.6): `fastboot flash <name> backup/bk/<name>.img`. For example, the stock kernel: `fastboot flash boot_a backup/bk/boot_a.img`.

Inside Alpine, remove the NixOS container:

```
$ doas rc-service nixos stop
$ doas rc-update del nixos default
$ doas rm -rf /var/lib/machines/redmi
```

## 8. Limitations and future work

### 8.1 Kernel features (Docker, systemd, NixOS)

The stock GKI configuration (`adb shell zcat /proc/config.gz`) is missing:

| Option | Needed for | Present |
|---|---|---|
| `CONFIG_PID_NS`, `CONFIG_IPC_NS` | Docker/Podman (`runc`), `systemd-nspawn` | No |
| `CONFIG_POSIX_MQUEUE` | Docker (`/dev/mqueue`) | No |
| `CONFIG_USER_NS` | Rootless containers, Nix build sandbox | No |
| `CONFIG_FHANDLE` | systemd | No |
| `CONFIG_CGROUP_PIDS` | Container process limits | No |
| `CONFIG_BRIDGE_NETFILTER`, `CONFIG_NETFILTER_XT_MATCH_ADDRTYPE` | Docker bridge networking | No |
| cgroup v2, `NET_NS`, `UTS_NS`, overlayfs, veth, bridge, NAT | Containers generally | Yes |

So **Docker, Podman and full NixOS (systemd) don't work** on the stock kernel.

**Done:** [§9](#9-custom-kernel-container-features) builds Google's exact kernel with the safe subset of these options, and [§10](#10-nixos-container) runs NixOS on it. 3 options can't be turned on without breaking Xiaomi's drivers: `SYSVIPC`, `CGROUP_PIDS`, `BRIDGE_NETFILTER` (§9.5). So Docker's default bridge networking, System V shared memory and per-service process limits stay unavailable. A device-specific kernel source tree also exists [24].

#### Testing kernels without flashing

A kernel can't brick this phone: the bootloader (`abl`, `xbl`) is never written, so *Power + Volume Down* always reaches fastboot, and `backup/bk/boot_a.img` restores the stock kernel. Test in this order, and flash only at the end:

1. **RAM boot.** `fastboot boot <image>` boots an image once, without writing it [10]. Verified on this phone. A copy of the stock `boot_a.img` with a marker added to the boot-header command line (the kernel itself untouched):

   ```
   $ magiskboot unpack -h backup/bk/boot_a.img
   $ sed -i 's/^cmdline=$/cmdline=redmi.rambootest=1/' header
   $ magiskboot repack backup/bk/boot_a.img boot_test.img
   $ adb reboot bootloader
   $ fastboot boot boot_test.img
   $ adb shell su -c 'cat /proc/cmdline' | tr ' ' '\n' | grep rambootest
   redmi.rambootest=1
   ```

   - `unpack -h` also writes the boot header to a file named `header`, where `cmdline=` can be edited. `repack` uses it [3].
   - Result: the RAM-booted image ran, while `init_boot` (Magisk root) and `vendor_boot` (startup scripts) still came from flash. After a normal reboot the marker was gone.
2. **Crash log.** The kernel keeps its console output in reserved RAM that survives a reboot (`CONFIG_PSTORE_RAM=y`, `ramoops`). After a test kernel fails, boot the normal kernel and read `/sys/fs/pstore/console-ramoops-0` as root.
3. **Watch for driver refusals.** `CONFIG_MODVERSIONS=y` makes every module check fingerprints of the kernel internals it uses. If an option changes them, Xiaomi's drivers won't load. `CONFIG_MODULE_SIG=y` without `MODULE_SIG_FORCE` means a self-built kernel's own signing key doesn't block modules.
4. **Flash** `boot_a` only after a RAM boot has worked.

### 8.2 Display server

Single apps: done with waypipe (§4.10). Still open: a full desktop (headless Sway + `wayvnc`), and GPU acceleration. Turnip can be built with a kgsl backend (Mesa build option `-Dfreedreno-kmds=kgsl`) [33], which would give Vulkan (and OpenGL through Zink) on the Adreno 610 from inside Alpine. That means compiling Mesa yourself, about 1 to 2 hours. Whether waypipe's GPU buffer sharing then works on top of kgsl is untested.

### 8.3 Android still running

Done: see [§4.9](#49-headless-mode-android-framework-off). What's left of Android in headless mode: the kernel, `init`, vendor hardware services, `adbd` and Magisk. Removing those as well would mean booting a different OS, which is the Nura/postmarketOS route (no port exists for `tapas`).

### 8.4 Battery

Done: see [§4.8](#48-battery-charge-cap). At setup time: health `Good`, `charge_full` 4848000 µAh of 5000000 µAh design (97%).

### 8.5 System updates

A HyperOS update replaces `boot`, `init_boot` and `vendor_boot`, which removes Magisk, the startup scripts and the custom kernel. Don't install updates, or reinstall Magisk and redo §9.6 afterwards.

## 9. Custom kernel (container features)

Goal: Google's **exact** kernel for this phone, rebuilt with the container features systemd needs, so that **every Xiaomi/Qualcomm driver still loads**. Result:

| | Stock kernel | Custom kernel |
|---|---|---|
| Version string | `5.15.123-android13-8-00044-g5682afbff3e0-ab11501453` | identical |
| Built by | `build-user@build-host` | `root@kbuild` |
| Modules loaded | 319 | 319 |
| Driver fingerprints (CRCs) checked against the phone's 494 modules | n/a | 23,991 / 23,991 match |
| PID, IPC, user namespaces, `FHANDLE`, POSIX message queues | no | **yes** |

### 9.1 Exact source and toolchain

The phone's version string names the source: git commit `5682afbff3e0` of Google's common kernel, built by Google's CI as build **11501453** (`-ab11501453`). That build's manifest still exists on Google's CI server and pins every repository [34][35]:

```
$ curl -LO https://ci.android.com/builds/submitted/11501453/kernel_aarch64/latest/raw/manifest_11501453.xml
```

| Repository | Revision (from the manifest) |
|---|---|
| `kernel/common` | `5682afbff3e05dd498ad1323704730374ef95383` (branch `android13-5.15-2023-10`) [36] |
| `kernel/build` (build scripts) | `3288d7ac659694818a76e0208383f9a78fb74e65` |
| `platform/prebuilts/clang/host/linux-x86` | `9f759dee5cdc5f85d076c642a192f6a9232f7058` |

A copy is in `setup/kernel/manifest_11501453.xml`. The source's `build.config.constants` names the compiler: `CLANG_VERSION=r450784e` (clang 14.0.7).

### 9.2 Build environment

Google's prebuilt clang expects a normal Linux filesystem layout, which NixOS doesn't have, so the build runs in a disposable Debian 12 container. PC:

```
$ incus launch images:debian/12 kbuild
$ incus exec kbuild -- bash
```

Inside `kbuild`:

```
# apt-get install -y git make bc bison flex libssl-dev libelf-dev cpio python3 lz4 curl \
      ca-certificates xz-utils kmod rsync dwarves zstd file binutils-aarch64-linux-gnu \
      cmake libdw-dev zlib1g-dev pkg-config
# mkdir /build && cd /build
# git init common && cd common
# git remote add origin https://android.googlesource.com/kernel/common
# git fetch --depth 1 origin 5682afbff3e05dd498ad1323704730374ef95383 && git checkout FETCH_HEAD
# cd /build && git init kbuild-scripts && cd kbuild-scripts
# git remote add origin https://android.googlesource.com/kernel/build
# git fetch --depth 1 origin 3288d7ac659694818a76e0208383f9a78fb74e65 && git checkout FETCH_HEAD
# cd /build && git clone --filter=blob:none --no-checkout --depth 1 --sparse \
      https://android.googlesource.com/platform/prebuilts/clang/host/linux-x86 prebuilts-clang
# cd prebuilts-clang && git sparse-checkout set clang-r450784e
# git fetch --depth 1 --filter=blob:none origin 9f759dee5cdc5f85d076c642a192f6a9232f7058
# git checkout 9f759dee5cdc5f85d076c642a192f6a9232f7058
```

- `git fetch --depth 1 origin <commit>` downloads that one commit without history (1.5 GB of source instead of many GB).
- The prebuilts repository holds dozens of compilers. `--filter=blob:none --sparse` plus `sparse-checkout set clang-r450784e` downloads only the one needed (1.8 GB). A plain `+archive` tarball download from googlesource kept breaking off at about 220 MB.

Google's build used **pahole 1.23** (`CONFIG_PAHOLE_VERSION=123` in the phone's config) to generate the kernel's type information (BTF). Debian 12 ships 1.24, so build 1.23 [37]:

```
# git clone --depth 1 --branch v1.23 https://git.kernel.org/pub/scm/devel/pahole/pahole.git /build/pahole
# cd /build/pahole && git submodule update --init --depth 1
# mkdir build && cd build && cmake -DCMAKE_INSTALL_PREFIX=/opt/pahole-1.23 -D__LIB=lib .. && make -j && make install
```

- 418 of the phone's 492 vendor modules carry BTF that refers to the kernel's. The phone's kernel has `CONFIG_MODULE_ALLOW_BTF_MISMATCH=y`, so a mismatch only prints a warning, but matching pahole keeps the build closest to Google's.

### 9.3 Reproduce the stock kernel

PC, get the phone's config:

```
$ adb shell su -c 'zcat /proc/config.gz' > phone.config
$ incus file push phone.config kbuild/build/phone.config
```

Inside `kbuild` (`setup/kernel/build-kernel.sh`):

```
# /build/build-kernel.sh /build/out-stock /build/phone.config
kernelrelease: 5.15.123-android13-8-00044-g5682afbff3e0-ab11501453
```

What the script reproduces from Google's build (`build.config.common`, `build.config.gki.aarch64`, `build/build.sh`) [34]:

| Piece | How |
|---|---|
| **Exported-symbol list** (`CONFIG_TRIM_UNUSED_KSYMS=y`) | The kernel exports only symbols named in Google's ABI lists. The script merges the same 32 files (`android/abi_gki_aarch64` and the vendor lists, including `_qcom` and `_xiaomi`) with Google's `process_symbols` and `flatten_symbol_list` tools into `abi_symbollist.raw` (7,760 symbols) and sets `CONFIG_UNUSED_KSYMS_WHITELIST` to it |
| **Config** | The phone's own `/proc/config.gz`, then `make olddefconfig`. It differs from Google's only in `CC_CAN_LINK*` and `UAPI_HEADER_TEST` (Google's toolchain could link test programs) |
| **Version string** | `.scmversion` = `-android13-8-00044-g5682afbff3e0` (the shallow clone has no history for `git describe`), plus `BUILD_NUMBER=11501453`, which `scripts/setlocalversion` appends as `-ab11501453` |
| **Compiler flags** | `LLVM=1 LLVM_IAS=1 KCFLAGS=-D__ANDROID_COMMON_KERNEL__` (from `build.config.common`) |

A build takes about 10 minutes on 24 cores.

> **Note:** **Module signatures don't matter on this phone.** All 319 loaded modules carry the `E` taint flag in `/proc/modules` (unsigned or unverified), even with Google's kernel. Google's own 2 modules (`zram`, `zsmalloc`) come from a different build than the kernel. So a self-built kernel with its own signing key loads exactly the same modules. `CONFIG_MODULE_SIG_FORCE` is off.

### 9.4 Check the build against the phone's drivers

Every module records a fingerprint (CRC) of each kernel symbol it uses (`CONFIG_MODVERSIONS=y`), and refuses to load if the kernel's differs [38]. Compare them all **before** booting. PC, copy the phone's modules:

```
$ adb exec-out su -c 'tar -cf - /vendor_dlkm/lib/modules /system_dlkm/lib/modules' | tar -C phone-modules -xf -
$ (cd phone-modules && mkdir vendor_boot && cd vendor_boot && magiskboot cpio <vendor_boot ramdisk.cpio> extract)
```

- The phone's 494 modules live in 3 places: `/vendor_dlkm` (236), `/system_dlkm` (2), and the `vendor_boot` ramdisk (256), which loads first.

Inside `kbuild` (`setup/kernel/crccheck.sh`):

```
# PATH=/usr/aarch64-linux-gnu/bin:$PATH /build/crccheck.sh /build/out-stock/Module.symvers /build/phone-modules
symbol checks: 23991 OK, 0 CRC mismatches, 0 missing exports; modules affected: 0
```

- For each module, `modprobe --dump-modversions` lists the CRCs it expects. The script compares them with the kernel's `Module.symvers`, skipping symbols that modules export to each other.

### 9.5 Choosing safe options

With all 12 wanted options on, the check fails: **12,260 mismatches, all 494 modules affected** (`module_layout` changes). To find the culprits quickly, `setup/kernel/optbisect.sh` turns on **one** option, compiles only 9 key files, and compares their CRCs with the stock build. In this kernel the CRC values are written to `<file>.o.symversions`, not into the object (`llvm-nm` shows only weak `__crc_*` references). `crccmp.sh` does the comparison.

| Option | CRCs changed (of 476) | Verdict |
|---|---|---|
| `PID_NS`, `IPC_NS`, `POSIX_MQUEUE`, `USER_NS`, `FHANDLE` | 0 | **safe** |
| `AUTOFS_FS`, `TMPFS_POSIX_ACL`, `TMPFS_XATTR`, `NETFILTER_XT_MATCH_ADDRTYPE` | 0 | **safe** |
| `SYSVIPC` | 359 | breaks the KMI (adds fields to `task_struct`) |
| `CGROUP_PIDS` | 303 | breaks the KMI (adds a cgroup subsystem) |
| `BRIDGE_NETFILTER` | 236 | breaks the KMI (changes `sk_buff` extensions) |

The 9 safe options are in `setup/kernel/container.fragment`. Build with them:

```
# /build/build-kernel.sh /build/out-safe /build/phone.config /build/container.fragment
# PATH=/usr/aarch64-linux-gnu/bin:$PATH /build/crccheck.sh /build/out-safe/Module.symvers /build/phone-modules
symbol checks: 23991 OK, 0 CRC mismatches, 0 missing exports; modules affected: 0
```

- Kept stable kernel interfaces like these are what Google calls the **KMI** [39]. An option that changes a structure in the KMI changes the CRCs of every symbol that uses it.
- Rerunning `build-kernel.sh` from scratch reproduced the flashed kernel's `Module.symvers` and `.config` byte for byte.

### 9.6 Test and install

PC, put the new kernel into a copy of the stock boot image (only the `kernel` part changes):

```
$ incus file pull kbuild/build/out-safe/arch/arm64/boot/Image Image-safe
$ magiskboot unpack backup/bk/boot_a.img
$ cp Image-safe kernel
$ magiskboot repack backup/bk/boot_a.img boot-safe.img
```

- `KERNEL_FMT [raw]` in `unpack`'s output: the boot image stores an uncompressed `Image`, so it's copied as is.

RAM-boot it first (§8.1), then check:

```
$ adb reboot bootloader && fastboot boot boot-safe.img
$ adb shell su -c 'cat /proc/version'          # … (root@kbuild) …
$ adb shell su -c 'cat /proc/modules' | wc -l  # 319, same as stock
$ adb shell su -c 'ls /proc/self/ns'           # now includes ipc, pid, user
```

Before flashing, back up the boot-related partitions (`setup/host/backup-partitions.sh`). PC:

```
$ adb push setup/host/backup-partitions.sh /data/local/tmp/bk.sh
$ adb shell su -c sh /data/local/tmp/bk.sh
$ adb pull /data/local/tmp/bk/ backup/
$ (cd backup/bk && sha256sum -c SHA256SUMS)
$ adb shell su -c rm -rf /data/local/tmp/bk /data/local/tmp/bk.sh
```

- The script `dd`s each partition from `/dev/block/bootdevice/by-name/<name>` into `/data/local/tmp/bk/` and writes `SHA256SUMS`: `boot`, `init_boot`, `vendor_boot`, `dtbo`, `vbmeta`, `vbmeta_system`, `recovery` (both slots) and `persist`. `persist` holds factory calibration (Wi-Fi, sensors); keep it safe.

Then flash it:

```
$ adb reboot bootloader
$ fastboot flash boot_a boot-safe.img
$ fastboot reboot
```

To go back: `fastboot flash boot_a backup/bk/boot_a.img`.

> **Note:** **User namespaces still fail, in Alpine and in the NixOS container**, even as root (`unshare --user` → `Operation not permitted`). That isn't the kernel: Linux refuses `CLONE_NEWUSER` to any process whose root directory isn't its mount namespace's root, i.e. any process in a chroot [40]. NixOS inherits this because `systemd-nspawn` is started from inside Alpine's chroot. Effects: Firefox prints `Sandbox: CanCreateUserNamespace() clone() failure: EPERM` and runs with its seccomp sandbox only, and Nix needs `sandbox = false`. A fix would start Alpine `switch_root`-style (moving its root onto the namespace's root) instead of with `chroot`; not done yet.

## 10. NixOS container

NixOS runs as a full system, systemd as PID 1, inside a `systemd-nspawn` container started from Alpine [41]. It shares the phone's network and kernel. Alpine stays underneath as the small "host" layer (SSH on port 22, Wi-Fi, battery cap).

```
Android kernel (custom, §9) ── Android init + vendor services + adbd + Magisk
  └─ Alpine chroot (/data/alpine/rootfs): OpenRC, sshd :22, wifi, battery-cap, nix-daemon
       └─ systemd-nspawn ── NixOS 26.11 (/var/lib/machines/redmi): systemd, sshd :2200
```

### 10.1 Nix in Alpine

Inside Alpine [42]:

```
$ doas apk add nix nix-openrc
$ doas tee -a /etc/nix/nix.conf <<'EOF'
experimental-features = nix-command flakes
sandbox = false
trusted-users = root chicken
max-jobs = auto
EOF
$ doas addgroup chicken nix
$ doas rc-update add nix-daemon default && doas rc-service nix-daemon start
```

- `nix-openrc` is the OpenRC service for the build daemon. Log out and back in for the `nix` group to apply.
- `sandbox = false`: Nix's build sandbox needs user namespaces, which a chroot can't create (§9.6). Almost everything comes prebuilt from `cache.nixos.org` anyway.

### 10.2 The NixOS configuration

The phone is a normal host in `~/nixos-config`: `hosts/redmi/`, added to `flake.nix` with

```
redmi = mkHost {
  system = "aarch64-linux";
  modules = [ ./hosts/redmi ];
};
```

So it uses the same pinned nixpkgs as the other hosts (`1d060086d60c`, NixOS 26.11; ARM binaries are in the binary cache), and `mkHost` adds the shared `modules/common` and `modules/profiles`. Every setting is explained in `hosts/redmi/README.md`. The ones that make it work on the phone:

| Setting | Why |
|---|---|
| `boot.isContainer = true` | No bootloader, kernel or hardware setup: nspawn provides all that [43] |
| `networking.firewall.enable = false`, `networking.useDHCP = false` | The container shares the phone's network namespace. A NixOS firewall would rewrite the **phone's** firewall rules, and DHCP would fight Alpine's `udhcpc` |
| `myProfiles.zram.enable = false` | A container can't load the zram module (same as `gitlab-runner`) |
| `user`, `timeZone`, `sshKeys` (`let` at the top of `default.nix`) | Username, time zone (`Asia/Tokyo`) and the SSH public keys allowed to log in: each a one-line change. More PCs: add their keys to `sshKeys` |
| `services.openssh.ports = [ 2200 ]` | Port 22 belongs to Alpine's sshd. NixOS starts sshd on demand through `sshd.socket` (no `sshd.service` unit) |
| `nix.settings.sandbox = false` | Nix's build sandbox needs user namespaces (§9.6) |
| `users.users.chicken.uid = 1000` | Same uid as in Alpine |

### 10.3 Build and install the system (first install only)

PC, from `~/nixos-config`: evaluate on the PC, build into **Alpine's** Nix store on the phone (it's ARM) [47]:

```
$ nix build --eval-store auto --store ssh-ng://redmi-wifi --no-link --print-out-paths \
      .#nixosConfigurations.redmi.config.system.build.toplevel
/nix/store/pax7cskil9218y522dh0swv37lc0c4qi-nixos-system-redmi-26.11.20261103.1d06008
```

- `--store ssh-ng://redmi-wifi` builds and stores the result in the phone's Alpine (the `redmi-wifi` SSH alias, port 22), through its `nix-daemon`. `--eval-store auto` keeps evaluation on the PC. Tested: 137 seconds, nearly everything fetched from `cache.nixos.org`. The result is the **same store path** that runs on the phone, so the build is reproducible.
- A `don't know how to build these paths` line before the copying starts is harmless.

Inside Alpine, install that path as the container's system:

```
$ doas setup/nixos-bootstrap/nixos-install-root.sh /nix/store/pax7…-nixos-system-redmi-… /var/lib/machines/redmi
```

- `nixos-install-root.sh` does what `nixos-install` does for a container. `nix copy --to "local?root=$ROOT"` copies the system into a **separate store** under the container root, `nix-env --store … -p …/profiles/system --set` registers it as the system profile, and `/sbin/init` links to `/nix/var/nix/profiles/system/init`: the `init` script (NixOS stage 2, which runs activation and then starts systemd) of whatever system the profile currently points to.

> **Warning:** Link `/sbin/init` to the **profile**, not to a specific `/nix/store/…-nixos-system-…/init`. Deploys (`nixos-rebuild switch`) update the profile but never `/sbin/init`, so a store-path link boots the **install-time system** after every reboot: here that meant no Cloudflare tunnel (visitors got `Error 1033`), no Quantum, no copyparty. Check after a reboot: `readlink -f /run/booted-system` must equal `readlink -f /nix/var/nix/profiles/system`. Fix an existing install (Alpine, as root): `ln -sfn /nix/var/nix/profiles/system/init /var/lib/machines/redmi/sbin/init`, then `rc-service nixos restart`.

### 10.4 Running it with systemd-nspawn

`systemd-nspawn` runs **in Alpine**, so it must come from Alpine's `/nix/store`. Pin one with a GC root so it never gets garbage-collected:

```
$ doas nix build github:NixOS/nixpkgs/1d060086d60cb76a40cf37109f979d88a5bd6396#systemd \
      --out-link /nix/var/nix/gcroots/nspawn-systemd
```

The command the service runs:

```
systemd-nspawn -D /var/lib/machines/redmi -M redmi --boot --register=no --keep-unit \
    --resolv-conf=copy-host --timezone=off --link-journal=no \
    --kill-signal=SIGRTMIN+3 --console=pipe
```

| Flag | Why (what failed without it) |
|---|---|
| `--boot` | Run `/sbin/init` (the current system profile's `init`) as PID 1 |
| `--register=no --keep-unit` | Without them: `Failed to open system bus`. nspawn asks the host's systemd (over D-Bus) to register the machine and create a scope unit, and Alpine has no systemd [41] |
| `--resolv-conf=copy-host` | DNS from Alpine's `/etc/resolv.conf` |
| `--kill-signal=SIGRTMIN+3` | When nspawn gets `SIGTERM` (OpenRC stopping the service), it sends systemd's "power off" signal to the container [41] |
| `--console=pipe` | No terminal: console output goes to the log |

Two host-side requirements:

- **cgroup v2 visible in Alpine.** Android mounts cgroup v2 at `/sys/fs/cgroup` as a separate filesystem, so a bind mount of `/sys` leaves it empty. Without it: `Failed to determine supported controllers`. `alpine-mount` (§4.3) now also runs `mount -o bind /sys/fs/cgroup "$R/sys/fs/cgroup"`. Android keeps every controller on cgroup **v1** (`/dev/memcg`, `/dev/cpuctl`, …), so the v2 tree has no controllers. systemd still tracks processes with it; it just can't apply resource limits [44].
- **A permanent machine ID.** Without `/etc/machine-id` in the container root, nspawn mounts a temporary one and `systemd-machine-id-commit.service` fails (state `degraded`). The service writes one on first start.

### 10.5 Start at boot

`setup/alpine/etc/init.d/nixos` and `setup/alpine/etc/conf.d/nixos`. Inside Alpine:

```
$ doas rc-update add nixos default
$ doas rc-service nixos start
```

- `command_background=yes` keeps nspawn running as a background service. `retry="TERM/60/KILL/5"` gives systemd 60 seconds to shut down cleanly.

Verified after a cold `adb reboot`, with nothing done by hand:

| Time after reboot | State |
|---|---|
| about 91 s | SSH into NixOS over Wi-Fi works (`ssh -p 2200`) |
| | `chicken@redmi: NixOS 26.11 (Zokor)`, PID 1 `systemd`, `systemctl is-system-running` → `running` |
| | Custom kernel, 6.9 GB free, Android apps: 0, `battery-cap` running |

### 10.6 Using NixOS

PC:

```
$ ssh -i ~/.ssh/redmi_ed25519 -p 2200 chicken@192.168.254.111
```

From Alpine, as root, without SSH (`nsenter` joins the container's namespaces, `-r` also uses its root directory [45]):

```
$ P=$(pgrep -f '^/run/current-system/systemd/lib/systemd/systemd')
$ doas nsenter -t $P -m -u -i -p -r -w /run/current-system/sw/bin/bash -l
```

To change the system, edit `hosts/redmi/` on the PC and deploy, like any remote NixOS host [48]:

```
$ cd ~/nixos-config
$ nixos-rebuild switch --flake .#redmi --target-host redmi-nixos --build-host redmi-nixos --sudo
```

- The PC evaluates the flake, the phone builds (`--build-host`, ARM) and activates (`--target-host`). `--sudo` uses the passwordless `sudo` of `chicken` (`security.sudo.wheelNeedsPassword = false`), and `nix.settings.trusted-users` lets the PC copy build inputs in. `redmi-nixos` is the SSH alias for port 2200.
- Tested: 72 seconds to add FileBrowser, switch the file services to the shared `storage` account and remove the old `copyparty` user, live with no restart.
- New files in `hosts/redmi/` must be `git add`ed first, because flakes only see files tracked by git.
- `Failed to read pids.max for control group …` during a switch is harmless: there's no pids controller (§9.5).
- If a fresh container still has Nix's sandbox enabled (a config from before `sandbox = false`), the first build fails with `error: cannot set loopback interface flags: Operation not permitted`. Add `--option sandbox false` once.

The NixOS login shell is fish (from `myProfiles.server`), so POSIX scripts sent over SSH need `ssh redmi-nixos 'bash -s' < script.sh`.

GUI apps work through waypipe (§4.10) once `waypipe` is in `environment.systemPackages`: `waypipe --no-gpu ssh redmi-nixos <app>`. Running a GUI app in a plain SSH session fails with `Error: no DISPLAY environment variable specified`. The host doesn't include waypipe now, since the phone is used as a server.

### 10.7 File hosting with copyparty

copyparty is a web file server: uploads from the browser that resume after dropped connections, share links, plus WebDAV/FTP/SFTP [46]. Files stay **plain files** in `/srv/storage`, so other tools (FileBrowser Quantum, rsync, Syncthing, backups) can use the same folder. nixpkgs has the package but no NixOS service, so `hosts/redmi/copyparty.nix` defines one.

Both file services (copyparty and FileBrowser Quantum, §10.8) run as one shared system account, `storage` (`hosts/redmi/storage.nix`), which owns `/srv/storage` and its folders `tmp`, `us` and `users` (created by `systemd.tmpfiles.rules`, mode `0700`).

| Part of `copyparty.nix` | Why |
|---|---|
| `User = "storage"`, `Group = "storage"`, `UMask = "0077"` | Runs as the shared account, not root. New files are private to it |
| `i: 127.0.0.1`, `p: 3923` | Listens **only on localhost**. Nothing on the network reaches copyparty directly: access goes through an SSH tunnel (below) or Cloudflare Tunnel + Access (§10.9) |
| `xff-hdr: cf-connecting-ip`, `xff-src: 127.0.0.1/32`, `rproxy: 1` | Logs the real visitor IP from Cloudflare's header, trusted only from `cloudflared` on localhost (§10.9) [46] |
| `e2dsa`, `hist: /var/lib/copyparty/hist`, `shr: /shr` | File index (search, dedup, resumable uploads) kept **outside** the files; share links under `/shr/` |
| `% /var/lib/copyparty/accounts.conf` | Accounts come from a file that isn't in the world-readable Nix store |
| `[/]` → `/srv/storage`, `rwmda: ${redmiUser}` | The whole storage for your account: read, write, move, delete, admin |
| `[/tmp]` → `/srv/storage/tmp`, `rwmd: *` | A scratch folder for **anyone without a copyparty password** (`*` = everyone): read, upload, move, delete. Shared and chaotic by design, like `/tmp`: anyone can delete anyone's files there. No access to the rest |
| `flags: vmaxb: 10g` | Caps `/tmp` at **10 GiB in total** (copyparty's volume size limit; `vmaxn` would cap the file count) |
| `StateDirectory = "copyparty"`, mode `0700` | Creates `/var/lib/copyparty` for the index and runtime state |
| `environment.PYTHONUNBUFFERED = "1"` | Python buffers its output when it isn't writing to a terminal, so copyparty's log lines reached the journal minutes late, in batches |
| `environment.XDG_CONFIG_HOME = "/var/lib/copyparty"` | Without it: `Cannot enable shares because runtime config is currently being stored in an untrusted emergency-fallback location`. A system user has no home folder for that state |
| `restartTriggers = [ config.environment.etc."copyparty.conf".source ]` | Restarts copyparty when `copyparty.conf` changes. Without it, a deploy that only changed the config file kept running the old config |

After the first deploy, create your login (random password, stored only on the phone). PC:

```
$ ssh redmi-nixos 'bash -s' <<'EOF'
PW=$(head -c 18 /dev/urandom | base64 | tr -d '/+=' | cut -c1-20)
printf '[accounts]\n  chicken: %s\n' "$PW" | sudo tee /var/lib/copyparty/accounts.conf >/dev/null; unset PW
sudo chown storage:storage /var/lib/copyparty/accounts.conf; sudo chmod 0600 /var/lib/copyparty/accounts.conf
sudo systemctl restart copyparty
EOF
$ ssh redmi-nixos sudo cat /var/lib/copyparty/accounts.conf
```

Then, from the PC, open an SSH tunnel and use copyparty at `http://localhost:3923`:

```
$ ssh -N -L 3923:localhost:3923 redmi-nixos
```

- `-L 3923:localhost:3923` forwards the PC's port 3923 to port 3923 **on the phone's localhost**, through SSH. Your SSH key is the login for the tunnel; `-N` runs no remote command.
- The login form has **only a password field**: copyparty identifies the account by its password. Without logging in you're a guest and only see `/tmp`.

Tested from the PC: copyparty from Wi-Fi refused (localhost only). Through the tunnel: guest upload to `/tmp` `201`, guest read OK, guest delete `200`; guest upload to `/` `401` and listing a private folder `403`; `chicken` listing a private folder `200`.

> **Note:** The first `nixos-rebuild` with copyparty took about 8 minutes: some Python dependencies were built on the phone. Later rebuilds take seconds.

### 10.8 File browsing with FileBrowser Quantum

FileBrowser Quantum is a modernized fork of FileBrowser: a dark card-style file view with sizes and thumbnails, indexed search, drag-and-drop and chunked uploads (10 MB pieces), share links, TOTP two-factor login, WebDAV, and a `proxy` login method that trusts a header from a reverse proxy [49]. nixpkgs has version 1.5.2 (`pkgs.filebrowser-quantum`) but no NixOS service, so `hosts/redmi/quantum.nix` defines one.

It has 2 ways in:
- **Through Cloudflare (§10.9):** Cloudflare Access verifies the visitor's email and passes it in the `Cf-Access-Authenticated-User-Email` header. Quantum's `proxy` login uses that email as the username and creates the account on the first visit, with **no folders** until you grant them (below). No second password.
- **Through an SSH tunnel:** no header, so Quantum shows its password login. The `chicken` account is the fallback admin when Cloudflare is down.

| Part of `quantum.nix` | Why |
|---|---|
| `settings` → `pkgs.formats.yaml` | The config file is generated from a Nix attribute set |
| `server.port = 8080`, `server.listen = "127.0.0.1"` | **Localhost only.** Quantum's docs warn that it "blindly accepts the header value as username", so it must not be reachable from the network, where anyone could send the header |
| `server.database`, `server.cacheDir` | Under `/var/lib/filebrowser-quantum` and `/var/cache/filebrowser-quantum` (`StateDirectory`/`CacheDirectory`, mode `0700`) |
| Source `Files` → `/srv/storage` | The whole storage, for admins |
| Source `us` → `/srv/storage/us` | The shared folder for the people you grant |
| Source `Personal` → `/srv/storage/users`, `createUserDir = true` | A private folder per granted person, `/srv/storage/users/<username>` |
| `defaultEnabled = false` on all 3 sources | **Deny by default.** Anyone in your Access policy can create a Quantum account by visiting, e.g. a copyparty guest. Without a grant they see no folders (tested: `user has no access to source` for all 3) |
| `auth.methods.proxy` → `header = "Cf-Access-Authenticated-User-Email"` | The email login (above) |
| `auth.methods.password.enabled = true`, `auth.adminUsername = redmiUser` | The password login and its admin account |
| `userDefaults.account.permissions` | Accounts may create, modify, delete, share and download in the folders they're granted. Quantum's default is download only. Directly under `userDefaults`, Quantum logs `migrating deprecated field 'permissions.delete'` |
| `quantum-grant` | A command for granting folders (below) |
| `EnvironmentFile = "-/var/lib/filebrowser-quantum/admin.env"` | Supplies `FILEBROWSER_ADMIN_PASSWORD`, so the password never enters the Nix store. Quantum reapplies it on every start. The `-` lets the service start before the file exists |
| `restartTriggers = [ configFile ]` | Restarts Quantum when its config changes |
| `User`/`Group = "storage"`, `UMask = "0077"`, `NoNewPrivileges = true` | Shared account, private files, no privilege escalation |

> **Note:** Quantum's current documentation describes version 2. In 1.5.2, `server.database` is a plain path (not a `database:` block), and `adminUsername`/`adminPassword` sit directly under `auth`. With the version-2 layout, 1.5.2 refuses to start (`cannot unmarshal map[string]interface {} into Go struct field Settings.Server`, `unknown field "adminPassword"`).

After the first deploy, create the admin password file (random, stored only on the phone). PC:

```
$ ssh redmi-nixos 'bash -s' <<'EOF'
F=/var/lib/filebrowser-quantum/admin.env
PW=$(head -c 24 /dev/urandom | base64 | tr -d '/+=' | cut -c1-24)
printf 'FILEBROWSER_ADMIN_PASSWORD=%s\n' "$PW" | sudo tee $F >/dev/null; unset PW
sudo chown storage:storage $F; sudo chmod 0600 $F
sudo systemctl restart filebrowser-quantum
EOF
$ ssh redmi-nixos sudo cat /var/lib/filebrowser-quantum/admin.env
```

Then log in as `chicken` through an SSH tunnel: `ssh -N -L 8080:localhost:8080 redmi-nixos`, then `http://localhost:8080`.

#### Granting folders

A new account has no folders. After the person logged in once through Cloudflare, grant them in one of 2 ways:

**With the command (phone):**

```
$ ssh redmi-nixos sudo quantum-grant mom@example.com
mom@example.com: us, Personal
$ ssh redmi-nixos sudo quantum-grant you@example.com --admin
you@example.com: Files, us, Personal, admin
```

It creates `/srv/storage/users/<email>`, then sets the account's sources and sidebar links through Quantum's API, logged in as `chicken` with the password from `admin.env` (hence `sudo`). Errors: `no account named … yet` (they haven't logged in), `invalid username` (`/` or a leading `.`), `run with sudo`.

**In the website (as an admin):**

1. **Files** → **users** → **New folder**, named exactly their email. Quantum refuses `Personal` until it exists: `MakeUserDirs: scope folder does not exist`.
2. Gear → **User Management** → pencil on their row → **+** → `us`, scope `/`; **+** → `Personal`, scope `/<their email>`. For an admin also **+** → `Files`, scope `/`, and **Administrator** on. **Save**.
3. They add the sources to their sidebar: pencil next to **Links**. The editor doesn't set sidebar links; without them the folders are accessible but have no shortcut.

The same page removes access: trash icon on a source row, or **DELETE** for the whole account.

Only the account named `adminUsername` (`chicken`) becomes admin automatically. Make your own email account an admin once, with `--admin` or step 2. Emails stay in Quantum's database on the phone, not in git.

> **Warning:** Renaming or removing a source in `quantum.nix` drops it from **existing** accounts (log: `source not found: /srv/storage/family (link name: Family)`). Grant it again.

Tested: a new account got `user has no access to source` for `Files`, `us` and `Personal`; after `quantum-grant`, `us` and `Personal` `200` and `Files` still refused; `../` paths `404`. Quantum refused from Wi-Fi; `chicken` password login `200`.

> **Note:** Quantum has **no per-user storage quotas** yet (its feature table lists "file space quotas" as in progress). The 10 GiB `/tmp` limit comes from copyparty (§10.7).

### 10.9 Public access with Cloudflare Tunnel and Access

**Cloudflare Tunnel** connects the phone to Cloudflare with an **outgoing** connection, so no router port is opened and the phone's IP stays hidden [50]. **Cloudflare Access** puts a login page in front of each hostname: only emails in your policy get a one-time code, and every other request is stopped at Cloudflare, before it reaches the phone [52][53].

```
browser ── https://files.<domain> ── Access app "redmi files" (family)          ── tunnel ── cloudflared ── localhost:8080 (Quantum)
browser ── https://cp.<domain>    ── Access app "redmi guest" (family + guests) ── tunnel ── cloudflared ── localhost:3923 (copyparty)
```

#### Step 1: the tunnel (Cloudflare dashboard)

1. **Zero Trust → Networks → Tunnels → Create a tunnel → Cloudflared**, and name it (e.g. `redmi`) [50].
2. Copy the **token** from the install command it shows (the long string starting with `ey`). It's a secret: it lets anyone run your tunnel.
3. **Public hostnames** (newer dashboards: **Published application routes**): `files.<domain>` → `http://localhost:8080`, and `cp.<domain>` → `http://localhost:3923`.

> **Note:** Removing a public hostname from the tunnel makes that subdomain return `530` (no route). Add it back the same way. If the dashboard reports an existing DNS record, delete the old CNAME (`<tunnel-id>.cfargotunnel.com`) under **DNS → Records** and save again.

#### Step 2: Access (Cloudflare dashboard), before testing the hostnames

Create **2 Access applications**, one per hostname, so guests can reach copyparty without ever being able to log in to Quantum. With 1 application for both hostnames, adding a guest's email would also let them into Quantum.

**Zero Trust → Access controls → Applications → Add an application → Self-hosted and private → Public DNS** [52], twice:

| Field | `redmi files` | `redmi guest` |
|---|---|---|
| Destinations | `files.<domain>` (Quantum) | `cp.<domain>` (copyparty) |
| Policies | `family`: Action **Allow**, Include → **Emails** → yours and your family's | `family` (pick it under **Add current policies**) and `guests`: **Allow**, Include → **Emails** → the guests' emails |
| Authentication | Only **One-time PIN**, with **Apply instant authentication** on | Same |

- **Policies are reusable:** create `family` once and attach it to both applications.
- **Apply instant authentication** skips the "choose a login method" screen. It only works with exactly 1 login method selected, so turn off "Accept all available identity providers" first.
- **Adding a guest later:** add their email to `guests`. They get a code for copyparty only, and there they can use `/tmp` only (§10.7).
- **Moving a hostname between applications:** stop the service first (`sudo systemctl stop copyparty`). In between it isn't covered by any application, so it would be reachable without a login.

With One-time PIN, Cloudflare only sends a code to emails allowed by the policy; the page says "A code has been emailed to you" either way, so nobody can test which emails are allowed [53]. A code expires after 10 minutes and works once.

#### Step 3: the token on the phone

Put the token in `/var/lib/cloudflared/token`: one line, nothing else (a trailing newline is fine), mode `0600`. PC:

```
$ ssh redmi-nixos 'sudo install -d -m 0700 /var/lib/cloudflared'
$ ssh redmi-nixos 'sudo tee /var/lib/cloudflared/token >/dev/null && sudo chmod 0600 /var/lib/cloudflared/token'
```

The second command waits for input: paste the token, press **Enter**, then **Ctrl+D**. It goes straight into the file, not into your shell history.

#### Step 4: the service

`hosts/redmi/cloudflared.nix`:

| Setting | Why |
|---|---|
| `cloudflared tunnel --no-autoupdate --protocol http2 run --token-file /var/lib/cloudflared/token` | Runs the dashboard-managed tunnel. `--protocol http2` uses TCP instead of the default QUIC (UDP) [51]: QUIC dropped all connections when packets were delayed (`timeout: no recent network activity`), causing `502` errors. `--token-file` reads the token from a file, so it isn't in the Nix store or the process list [51]. Updates come from nixpkgs, not cloudflared itself |
| `users.users.cloudflared`, `User`/`Group = "cloudflared"` | Its own account, not root |
| `StateDirectory = "cloudflared"`, mode `0700` | `/var/lib/cloudflared`, owned by `cloudflared` |
| `unitConfig.ConditionPathExists` | Skips the service until the token exists, instead of failing |
| `Restart = "always"`, `RestartSec = 5` | Reconnects after Wi-Fi drops |

After the deploy, give the token to the service's account and restart it:

```
$ ssh redmi-nixos 'sudo chown -R cloudflared:cloudflared /var/lib/cloudflared && sudo systemctl restart cloudflared-tunnel'
$ ssh redmi-nixos 'sudo journalctl -u cloudflared-tunnel -n 30 --no-pager | grep Registered'
```

Expected: 4 lines like `INF Registered tunnel connection connIndex=0 … protocol=quic`. A few `Failed to fetch features … i/o timeout` errors right after start are harmless (DNS not ready yet).

> **Note:** The usual systemd way to pass secrets, `LoadCredential=`, fails in this container: `Failed to set up credentials: Permission denied` (status `243/CREDENTIALS`). It needs a private mount, which the container doesn't allow. That's why the token file is owned by the service account instead.

#### Results

Tested:
- Both hostnames without logging in: `302` to the Cloudflare login page, uploads included. The login redirects carry different application ids (`kid=…`), so each hostname has its own policy.
- An email not in the policy never received a code.
- After logging in, Quantum opened directly, as the email account.
- **Header spoofing:** a logged-in request with a fake `Cf-Access-Authenticated-User-Email: spoof-test@example.com` was still logged in as the real email, and no `spoof-test` account was created. Cloudflare sets that header itself from the verified login [54].

copyparty sees every request as coming from `127.0.0.1` (from `cloudflared`). `xff-hdr: cf-connecting-ip` and `rproxy: 1` make it log the real visitor IP from Cloudflare's header, trusted only from `xff-src: 127.0.0.1/32` [46]. Tested: a request with `cf-connecting-ip: 203.0.113.7` was logged as `203.0.113.7`, one without it as `127.0.0.1`.

### 10.10 What can't run here: PostgreSQL

PostgreSQL needs a small amount of System V shared memory, and `CONFIG_SYSVIPC` is one of the 3 options that break Xiaomi's drivers (§9.5). So anything that **requires** PostgreSQL won't run: GitLab, Immich. Choose software that works with SQLite or MariaDB instead, for example **Forgejo** (`services.forgejo`, `database.type = "sqlite3"`) as a Git server.

### 10.11 Sync server (akon-sync)

akon-sync is the self-hosted sync server of Akon Money: the phones of the people you invite sync their encrypted expense data through it. It stores only ciphertext and never needs its public hostname. Its full runbook is in the akon-money repository: [`server/selfhost/README.md`](https://github.com/0x42697262/akon-money/blob/main/server/selfhost/README.md). `sync.example.com` below stands for your hostname; keep the real one out of git.

The config is `hosts/redmi/akon-sync.nix` (explained in `README.md`): the akon-money flake's module, port `8790` on localhost, invite-only registration, daily backups to `/var/backup/akon-sync`.

#### Step 1: pin akon-money and deploy (PC)

`flake.nix` has the input `akon-money = github:0x42697262/akon-money`, but `flake.lock` has no entry for it yet. Without one, Nix locks the input by itself to whatever akon-money's GitHub `main` is at that moment: an older `main` has no `nixosModules`, so redmi fails to evaluate (`attribute 'nixosModules' missing`), and a deploy of **any other host** quietly writes that unreviewed rev into `flake.lock`. So, in this order, before any deploy:

1. Push akon-money's reviewed `main` to GitHub.
2. Merge the akon-sync branch into `main` here.
3. Lock and commit, then deploy:

```
$ cd ~/nixos-config
$ nix flake update akon-money
$ git diff flake.lock            # only akon-money and its inputs added, its rev the reviewed commit
$ git add flake.lock && git commit -m 'flake: lock akon-money'
$ nixos-rebuild switch --flake .#redmi --target-host redmi-nixos --build-host redmi-nixos --sudo
```

- Never lock it to a local path (`git+file://…`). It would deploy from this PC (the PC fetches the sources and copies them to the phone), but the committed lock would point at an unpushed local checkout that no other machine or clone can resolve, and it skips the rule that the server runs a reviewed, pushed commit.
- The first deploy compiles akon-sync on the phone (Rust; not in `cache.nixos.org`), so it takes longer than usual.
- After the deploy `akon-sync.service` is `inactive`: it waits for the setup file (Step 2). That's expected.

#### Step 2: the server setup (once)

```
$ ssh redmi-nixos sudo akon-sync setup
$ ssh redmi-nixos sudo systemctl start akon-sync
```

- `setup` prints the **public key** (64 hex digits). The app pins it; you need it in Step 4. `ssh redmi-nixos sudo akon-sync public-key` prints it again.
- **Copy the secret to 2 offline places** (a password manager and a USB stick): `ssh redmi-nixos sudo cat /var/lib/akon-sync/server-setup`. Losing it locks every account out; `setup` never replaces an existing one.
- Check: `ssh redmi-nixos curl -s http://127.0.0.1:8790/v1/head` answers `{"code":"Unauthenticated"}`, and `journalctl -u akon-sync` shows `listening on 127.0.0.1:8790 (registration: invite)`.

#### Step 3: the tunnel hostname (Cloudflare dashboard)

Your tunnel (§10.9) → **Public hostnames** → add `sync.example.com` → `http://127.0.0.1:8790`.

- **No Access application** for this hostname: the app talks to the server directly and can't do an email login. Sign-up is protected by invites instead.
- Then add a WAF rate-limiting rule on that hostname (**Security → WAF → Rate limiting rules**): the server limits itself, but the edge keeps a flood off the phone's CPU.

#### Step 4: the app build (GitHub, akon-money repository)

**Settings → Secrets and variables → Actions → Variables** (variables, not secrets: both are public values):

| Variable | Value |
|---|---|
| `AKON_SYNC_SERVER_URL` | `https://sync.example.com` (your hostname) |
| `AKON_SYNC_SERVER_KEY` | The public key from Step 2 |

Then tag a release (akon-money's `AGENTS.md`, Releases); the release workflow builds them into the app.

#### Step 5: invites and phones

```
$ ssh redmi-nixos sudo akon-sync-invite
```

It prints a one-time code, valid for 7 days. On each phone: export a `.db` backup in the app first, install the release, then sign up with the code. One code per person. `sudo akon-sync invite --list` lists them (without their codes), `sudo akon-sync invite --revoke <code>` deletes one, `sudo akon-sync account` lists the accounts.

#### Backups and restore

`akon-sync-backup.timer` writes `/var/backup/akon-sync/sync-<time>.db` daily (consistent, integrity-checked, `0600`) and keeps the newest 14. `phone-health` shows the newest one's age. Backups hold what the server holds, **not** `server-setup`: keep that separately (Step 2). The backups **never leave the phone**: they sit on the same partition as the live database, so losing the phone loses both. For an off-phone copy, now and then: `ssh redmi-nixos sudo cat /var/backup/akon-sync/sync-<time>.db > sync-<time>.db` on the PC (it's ciphertext, safe on any disk); restoring it on a new server also needs the offline copy of `server-setup`. A backup taken before anyone signed up is refused by `restore` ("no backup of this server"); there's nothing in it to restore anyway.

Restore (a server rollback), with an **absolute** path: the commands run as the `akon-sync` user, which can't read a relative path in your home folder.

```
$ ssh redmi-nixos 'bash -s' <<'EOF'
set -e
B=/var/backup/akon-sync/sync-<time>.db
sudo systemctl stop akon-sync
sudo akon-sync check --file "$B"
sudo akon-sync restore "$B"
sudo systemctl start akon-sync
EOF
```

- `ls` the folder first: `ssh redmi-nixos sudo ls /var/backup/akon-sync`.
- The replaced database is kept as `/var/lib/akon-sync/sync.db.before-restore`. On any failure `restore` changes nothing.
- Devices that synced after the backup notice the rollback: on the one with the newest data, run **Reset the server copy**; the others re-join. Invites redeemed after the backup work again until they expire; revoke any you don't want.

> **Note:** In this container the module's `IPAddressAllow`, `MemoryMax` and `TasksMax` are accepted but not enforced (no BPF firewall, no cgroup controllers, §10.4). The localhost bind keeps the network out; it doesn't keep out other programs on the phone itself, which share its network.

## References

1. Magisk: Installation. <https://topjohnwu.github.io/Magisk/install.html>
2. Magisk: Developer Guides, sections "Boot Scripts" and "Root Directory Overlay System". <https://topjohnwu.github.io/Magisk/guides.html>
3. Magisk: Magisk Tools (`magiskboot`). <https://topjohnwu.github.io/Magisk/tools.html>
4. Magisk: Internal Details (`MAGISKTMP`, `post-fs-data.d`, `service.d`). <https://topjohnwu.github.io/Magisk/details.html>
5. Magisk releases. <https://github.com/topjohnwu/Magisk/releases>
6. AOSP: fastbootd (`fastboot fetch`). <https://source.android.com/docs/core/architecture/bootloader/fastbootd>
7. AOSP: Vendor boot partitions. <https://source.android.com/docs/core/architecture/partitions/vendor-boot-partitions>
8. AOSP: Generic boot partition (`init_boot`). <https://source.android.com/docs/core/architecture/partitions/generic-boot>
9. AOSP: Generic Kernel Image (GKI) project. <https://source.android.com/docs/core/architecture/kernel/generic-kernel-image>
10. AOSP: Locking and unlocking the bootloader. <https://source.android.com/docs/core/architecture/bootloader/locking_unlocking>
11. Android Developers: Android Debug Bridge (adb). <https://developer.android.com/tools/adb>
12. Android Developers: SDK Platform-Tools. <https://developer.android.com/tools/releases/platform-tools>
13. Alpine Linux: Downloads (checksums, signing key). <https://alpinelinux.org/downloads/>
14. Alpine User Handbook: Working with the Alpine Package Keeper (apk). <https://docs.alpinelinux.org/user-handbook/0.1a/Working/apk.html>
15. OpenDoas (Alpine's `doas`). <https://github.com/Duncaen/OpenDoas>
16. OpenRC user guide. <https://github.com/OpenRC/openrc/blob/master/user-guide.md>
17. Alpine User Handbook: Working with OpenRC. <https://docs.alpinelinux.org/user-handbook/0.1a/Working/openrc.html>
18. OpenBSD manual: `sshd_config(5)`. <https://man.openbsd.org/sshd_config>; `doas.conf(5)`. <https://man.openbsd.org/doas.conf>
19. `ssh-keygen(1)`. <https://man.archlinux.org/man/ssh-keygen.1>; `sshd(8)`. <https://man.archlinux.org/man/sshd.8>
20. Linux kernel: Shared subtrees. <https://www.kernel.org/doc/html/latest/filesystems/sharedsubtree.html>; `mount(8)`. <https://man.archlinux.org/man/mount.8>
21. `chroot(2)`. <https://man7.org/linux/man-pages/man2/chroot.2.html>
22. `mount_namespaces(7)`. <https://man7.org/linux/man-pages/man7/mount_namespaces.7.html>
23. apk-tools source and documentation. <https://github.com/alpinelinux/apk-tools>
24. Kernel tree for topaz/tapas (5.15). <https://github.com/romiyusnandar/kernel_xiaomi_bengal_515>
25. AOSP source: `toolbox/start.cpp` (`start`/`stop` with no arguments control `netd`, `surfaceflinger`, `audioserver`, `zygote`). <https://android.googlesource.com/platform/system/core/+/refs/heads/main/toolbox/start.cpp>
26. AOSP: Android Init Language (`start`, `stop`, `class_stop`, triggers, `exec`). <https://android.googlesource.com/platform/system/core/+/refs/heads/main/init/README.md>
27. wpa_supplicant. <https://w1.fi/wpa_supplicant/>
28. Annotated example `wpa_supplicant.conf`. <https://w1.fi/cgit/hostap/plain/wpa_supplicant/wpa_supplicant.conf>
29. AOSP: MAC randomization behavior. <https://source.android.com/docs/core/connect/wifi-mac-randomization-behavior>
30. `ip-rule(8)` (policy routing). <https://man7.org/linux/man-pages/man8/ip-rule.8.html>
31. BusyBox command help (`udhcpc`). <https://busybox.net/downloads/BusyBox.html>
32. waypipe. <https://gitlab.freedesktop.org/mstoeckl/waypipe>
33. Mesa build options: `freedreno-kmds` (default `msm`; choices `msm`, `kgsl`, `virtio`, `wsl`). <https://gitlab.freedesktop.org/mesa/mesa/-/raw/main/meson.options>
34. AOSP: Building kernels. <https://source.android.com/docs/setup/build/building-kernels>
35. Google CI: manifest of kernel build 11501453. <https://ci.android.com/builds/submitted/11501453/kernel_aarch64/latest/raw/manifest_11501453.xml>
36. `kernel/common` at commit `5682afbff3e0`. <https://android.googlesource.com/kernel/common/+/5682afbff3e05dd498ad1323704730374ef95383>
37. pahole (dwarves). <https://git.kernel.org/pub/scm/devel/pahole/pahole.git>
38. Linux kernel: Building external modules (symbols and `Module.symvers`, CRCs). <https://docs.kernel.org/kbuild/modules.html>
39. AOSP: Stable kernel module interface (KMI). <https://source.android.com/docs/core/architecture/kernel/stable-kmi>
40. `unshare(2)` (`EPERM`: `CLONE_NEWUSER` from a chroot). <https://man7.org/linux/man-pages/man2/unshare.2.html>
41. `systemd-nspawn(1)`. <https://www.freedesktop.org/software/systemd/man/latest/systemd-nspawn.html>
42. Alpine package `nix`. <https://pkgs.alpinelinux.org/package/edge/community/aarch64/nix>
43. NixOS manual (containers, `boot.isContainer`). <https://nixos.org/manual/nixos/stable/>
44. Linux kernel: Control Group v2. <https://docs.kernel.org/admin-guide/cgroup-v2.html>
45. `nsenter(1)`. <https://man7.org/linux/man-pages/man1/nsenter.1.html>
46. copyparty. <https://github.com/9001/copyparty>
47. Nix manual: SSH store (`ssh-ng://`) <https://nix.dev/manual/nix/stable/store/types/experimental-ssh-store>; `nix build --eval-store` <https://nix.dev/manual/nix/stable/command-ref/new-cli/nix3-build.html>
48. `nixos-rebuild(8)` (`--target-host`, `--build-host`, `--sudo`), at the pinned nixpkgs revision. <https://github.com/NixOS/nixpkgs/blob/1d060086d60cb76a40cf37109f979d88a5bd6396/pkgs/by-name/ni/nixos-rebuild-ng/nixos-rebuild.8.scd>
49. FileBrowser Quantum. <https://github.com/gtsteffaniak/filebrowser>
50. Cloudflare: Create a tunnel (dashboard). <https://developers.cloudflare.com/cloudflare-one/networks/connectors/cloudflare-tunnel/get-started/create-remote-tunnel/>
51. Cloudflare: Tunnel run parameters (`--token-file`). <https://developers.cloudflare.com/cloudflare-one/networks/connectors/cloudflare-tunnel/configure-tunnels/run-parameters/>
52. Cloudflare: Publish a self-hosted application to the Internet. <https://developers.cloudflare.com/cloudflare-one/access-controls/applications/http-apps/self-hosted-public-app/>
53. Cloudflare: One-time PIN login. <https://developers.cloudflare.com/cloudflare-one/integrations/identity-providers/one-time-pin/>
54. Cloudflare: Create custom headers for Cloudflare Access-protected origins with Workers (shows the `Cf-Access-Authenticated-User-Email` header). <https://developers.cloudflare.com/cloudflare-one/tutorials/access-workers/>
55. Linux kernel ABI: `/sys/power` (`wake_lock`, `wake_unlock`, `suspend_stats`). <https://www.kernel.org/doc/Documentation/ABI/testing/sysfs-power>
56. Linux wireless: `iw` (`power_save`). <https://wireless.docs.kernel.org/en/latest/en/users/documentation/iw.html>

Further reading on the Alpine wiki (blocks automated access, so these weren't machine-verified; open them in a browser): *Alpine Linux in a chroot*, *OpenRC*, *Alpine Package Keeper*, *Doas*, *OpenSSH*, *Setting the timezone*, all under <https://wiki.alpinelinux.org/>.
