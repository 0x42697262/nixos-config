# redmi

NixOS 26.11 running as a container on a **Xiaomi Redmi Note 12 4G** (`tapas`, `aarch64`) whose screen is dead. Used as a headless home server: file hosting, SSH, and whatever gets added here.

The full build and rescue guide, from regaining access to the phone up to this container, is [SETUP.md](SETUP.md). Its scripts are in [setup/](setup/).

## How it runs

```
Android kernel (custom build, SETUP.md §9) ── Android init + vendor services + adbd + Magisk
  └─ Alpine Linux chroot: OpenRC, sshd :22, Wi-Fi in headless mode, battery cap, nix-daemon
       └─ systemd-nspawn ── this host (NixOS): systemd, sshd :2200, copyparty :3923, FileBrowser :8080
```

- **Android stays.** Its kernel, init and vendor services drive the hardware (Wi-Fi firmware, storage encryption, charging). In headless mode its app layer is stopped (SETUP.md §4.9).
- **Alpine is the base layer.** It works on any kernel, keeps SSH on port 22 even if NixOS fails to boot, and has full access to the hardware (Wi-Fi, battery). It starts this container through its `nixos` OpenRC service (SETUP.md §10.4–13.5).
- **NixOS shares the phone's network.** No private network namespace, so services here are reachable at the phone's address.

## Files

| File | Contents |
|---|---|
| `default.nix` | Container basics, SSH, user, Nix settings |
| `storage.nix` | The `storage` system account that owns the shared file folder |
| `copyparty.nix` | copyparty file server (systemd service written here; nixpkgs has no module) |
| `filebrowser.nix` | FileBrowser web file manager (nixpkgs module) |
| `health.nix` | The `phone-health` command: battery and storage health report |
| `SETUP.md` | ArchWiki-style guide for the whole phone |
| `setup/` | Scripts and config files used by SETUP.md (Alpine, kernel build, NixOS bootstrap) |

## Settings explained

### default.nix

| Setting | Why |
|---|---|
| `let user = "chicken"` | Username, used for the account, Nix trust and copyparty's permissions |
| `let timeZone = "Asia/Tokyo"` | Time zone, applied with `lib.mkForce` so changing it here always wins over `modules/common/locale.nix` |
| `let sshKeys = [ … ]` | Public SSH keys allowed to log in. Add one line per PC |
| `_module.args.redmiUser = user` | Makes the username available to this host's other files as the `redmiUser` argument (used by `copyparty.nix`) |
| `boot.isContainer = true` | No bootloader, kernel or hardware management; nspawn provides the environment |
| `networking.hostName = "redmi"` | Container hostname (nspawn gives it its own UTS namespace) |
| `networking.useDHCP = false` | Alpine's `udhcpc` (headless mode) or Android owns `wlan0`. NixOS must not run a DHCP client on the shared network |
| `networking.firewall.enable = false` | The network namespace is shared with Android and Alpine. A NixOS firewall would rewrite the **phone's** iptables rules |
| `myProfiles.zram.enable = false` | A container can't load the zram kernel module (same as `gitlab-runner`) |
| `myProfiles.server.enable = true` | Same baseline as other servers: fish + tide, Neovim/Vim, git, tmux. Note: fish becomes the login shell, so POSIX scripts over SSH need `bash -s` |
| `myProfiles.interactive.enable = true` | The full CLI toolset on top: lazygit, direnv, zellij, btop, fd, fzf, lsd, ripgrep, ncdu, lsof, curl, wget, unzip, and an SSH agent (`programs.ssh.startAgent`, a systemd user service). Overlaps with `server` (shell, editors, git, tmux) merge without conflict. Everything is in the ARM binary cache; only a small tmux helper (`utempter` wrapper) builds on the phone |
| `services.openssh.ports = [ 2200 ]` | Port 22 belongs to Alpine's sshd. NixOS runs sshd on demand through `sshd.socket` |
| `PasswordAuthentication`, `KbdInteractiveAuthentication = false`; `PermitRootLogin = "no"` | Key-only login, no root |
| `users.users.${user}.uid = 1000` | Same uid as the user in Alpine, so files shared between both keep their owner |
| `openssh.authorizedKeys.keys = sshKeys` | The keys from the `let` block (public keys, safe in a public repo) |
| `security.sudo.wheelNeedsPassword = false` | Needed for remote deploys (`nixos-rebuild --sudo`) without a password prompt |
| `nix.settings.trusted-users = [ "root" user ]` | Lets the PC copy build inputs to the phone during `nixos-rebuild --build-host` |
| `nix.settings.sandbox = false` | Nix's build sandbox needs user namespaces. They're refused here because the container is started from Alpine's chroot (SETUP.md §9.6) |
| `system.stateVersion = "26.11"` | The release this container was first installed with. Keep it |

### storage.nix

| Setting | Why |
|---|---|
| `users.users.storage` (system user) and `users.groups.storage` | Shared service account for copyparty and FileBrowser. FileBrowser's module creates its root folder with mode `0700` for its own user, so both services must run as the same account to see the same files |

### copyparty.nix

| Setting | Why |
|---|---|
| `/etc/copyparty.conf` → `p: 3923` | Listen port |
| `e2dsa` | File index: search, dedup and resumable uploads |
| `hist: /var/lib/copyparty/hist` | Keeps the index **out of** `/srv/storage`, so the files folder stays clean |
| `shr: /shr` | Enables share links under `/shr/` |
| `% /var/lib/copyparty/accounts.conf` | Accounts come from a file outside the world-readable Nix store |
| `[/]` → `/srv/storage`, `accs: rwmda: ${redmiUser}` | The share and its permissions: read, write, move, delete, admin |
| `User`/`Group = "storage"`, `UMask = "0077"` | Shared account, private files |
| `StateDirectory = "copyparty"`, `StateDirectoryMode = "0700"` | systemd creates `/var/lib/copyparty` owned by `storage` |
| `environment.XDG_CONFIG_HOME = "/var/lib/copyparty"` | copyparty refuses to enable share links without a private writable config location (`untrusted emergency-fallback location`). A system user has no home folder |
| `Restart = "on-failure"` | Restart after crashes |

### filebrowser.nix

| Setting | Why |
|---|---|
| `services.filebrowser.enable = true` | nixpkgs' FileBrowser module (2.63) |
| `user`/`group = "storage"` | Same account as copyparty |
| `settings.address = "0.0.0.0"` | Listen on the network. The module's default is `localhost` |
| `settings.port = 8080` | Web UI port |
| `settings.root = "/srv/storage"` | The shared folder. The module creates it (`0700`, `storage`) |

### health.nix

`phone-health` prints a battery and storage report, like `smartctl` for this phone. The storage is UFS flash, which `smartctl` doesn't support, so it reads the kernel's `/sys` files instead. Run it as any user; no root needed, since the container can read `/sys`.

```
$ ssh redmi-nixos phone-health
Battery
  status           Discharging
  health           Good
  charge           72%
  capacity         97.0% of design (4848 / 5000 mAh)
  temperature      29.0 C
  power            4.03 V, -154 mA (-0.62 W, negative = discharging)
  charging         paused (battery cap)
  cycle count      2 (unreliable on this phone)

Storage (UFS)
  chip             SAMSUNG KM8F9001JM-B813, UFS 2.2
  wear (area A)    0-10% of rated life used
  wear (area B)    0-10% of rated life used
  spare blocks     normal
  filesystem       16G used of 227G (7%), 211G free
```

| Line | Source | How to read it |
|---|---|---|
| `capacity` | `charge_full` / `charge_full_design` in `/sys/class/power_supply/battery/` | **Battery wear.** 100% = new. Replacement is usually worth considering below about 80% |
| `health` | `health` (same folder) | The charger chip's verdict: `Good`, or `Overheat`, `Dead`, … |
| `power` | `voltage_now` (µV) × `current_now` (µA) | Negative = running from the battery |
| `charging` | `/sys/class/qcom-battery/input_suspend` | `paused` = the battery cap in Alpine is holding the charge between 60% and 80% |
| `cycle count` | `cycle_count` | Not trustworthy on this phone (it resets); use `capacity` instead |
| `wear (area A/B)` | `life_time_estimation_a/b` in the UFS controller's `health_descriptor/` | **Flash wear**, the UFS equivalent of SMART's "percentage used": `0x01` = 0–10%, each step +10%, `0x0B` = past rated life. The 2 values cover the chip's 2 memory types |
| `spare blocks` | `eol_info` (same folder) | `normal`, then `WARNING` (80% of spare blocks used) and `CRITICAL` (90%). Back up and plan a replacement at `WARNING` |
| `filesystem` | `df -h /` | Space on the phone's `/data` partition, which also holds Alpine and this container |

- `writeShellApplication` runs ShellCheck on the script during the build, and puts `coreutils` and `gawk` on its `PATH`.
- The UFS controller folder is found by pattern (`/sys/devices/platform/soc/*.ufshc`); on this phone it's `4804000.ufshc`.

## Services and ports

| Port | Service | Layer |
|---|---|---|
| 22 | SSH (`ssh redmi-wifi`, or `ssh redmi` over USB with `adb forward tcp:2222 tcp:22`) | Alpine |
| 2200 | SSH (`ssh redmi-nixos`) | this host |
| 3923 | copyparty: `http://<phone IP>:3923` | this host |
| 8080 | FileBrowser: `http://<phone IP>:8080` | this host |

Plain `http://` is unencrypted. Use it at home, or through Tailscale from outside.

## Secrets (on the phone only, not in git)

| File | Contents | Read with |
|---|---|---|
| `/var/lib/copyparty/accounts.conf` | copyparty password (`[accounts]` → `chicken: <password>`) | `ssh redmi-nixos sudo cat /var/lib/copyparty/accounts.conf` |
| `/var/lib/filebrowser/chicken.password` | FileBrowser password for `chicken` | `ssh redmi-nixos sudo cat /var/lib/filebrowser/chicken.password` |
| `/var/lib/filebrowser/database.db` | FileBrowser users, settings, share links | (binary) |

How these were created, and how to recreate them: SETUP.md §10.7 (copyparty) and §10.8 (FileBrowser). The copyparty login form only asks for the password.

## Deploying changes

From the PC:

```
cd ~/nixos-config
git add hosts/redmi
nixos-rebuild switch --flake .#redmi --target-host redmi-nixos --build-host redmi-nixos --sudo
```

- The PC evaluates; the phone builds (it's `aarch64`) and activates. About 1 to 2 minutes for small changes; anything not in `cache.nixos.org` gets compiled on the phone (copyparty's Python dependencies took about 8 minutes once).
- `git add` matters: flakes only see files tracked by git.
- `Failed to read pids.max for control group …` messages are harmless (no pids cgroup controller on this kernel).

PC SSH aliases used above (in `~/.ssh/config`; template in `setup/host/ssh_config.snippet`):

| Alias | Target |
|---|---|
| `redmi-nixos` | this host, `192.168.254.111:2200`, key `~/.ssh/redmi_ed25519` |
| `redmi-wifi` | Alpine, `192.168.254.111:22`, same key |
| `redmi` | Alpine over USB, `127.0.0.1:2222` (after `adb forward tcp:2222 tcp:22`) |

## Fresh install on a phone

Follow SETUP.md in order, starting from a rooted phone with ADB access (§3): Alpine (§4), custom kernel (§9), NixOS (§10). The NixOS part from this repository:

```
nix build --eval-store auto --store ssh-ng://redmi-wifi --no-link --print-out-paths \
    .#nixosConfigurations.redmi.config.system.build.toplevel
```

then, inside Alpine, `doas setup/nixos-bootstrap/nixos-install-root.sh <that path> /var/lib/machines/redmi` and `doas rc-service nixos start` (SETUP.md §10.3–13.5).

## Limits of this host

| Limit | Cause | Effect |
|---|---|---|
| No PostgreSQL | Needs System V IPC; `CONFIG_SYSVIPC` would break Xiaomi's drivers (SETUP.md §9.5) | No GitLab, Immich. Use SQLite/MariaDB software (e.g. Forgejo) |
| No user namespaces | Container started from a chroot (SETUP.md §9.6) | Nix sandbox off; browser and Flatpak-style sandboxes reduced |
| No pids cgroup / resource limits | Android keeps cgroup controllers on v1 | `TasksMax`, `MemoryMax` etc. aren't enforced |
| No GPU | Android's GPU driver (kgsl) isn't supported by stock Mesa | Software rendering only |
| No mobile data in headless mode | Android's telephony service is part of the framework that headless mode stops | Mobile data only with headless mode off (`rm /data/alpine/headless`), managed by Android |
| CPU class | Snapdragon 685, roughly a Celeron N5100 / Pentium Silver N5000 | Fine for file serving and light services |
