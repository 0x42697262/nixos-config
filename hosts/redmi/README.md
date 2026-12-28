# redmi

NixOS 26.11 running as a container on a **Xiaomi Redmi Note 12 4G** (`tapas`, `aarch64`) whose screen is dead. Used as a headless home server: file hosting, SSH, and whatever gets added here.

The full build and rescue guide, from regaining access to the phone up to this container, is [SETUP.md](SETUP.md). Its scripts are in [setup/](setup/).

## How it runs

```
Android kernel (custom build, SETUP.md §9) ── Android init + vendor services + adbd + Magisk
  └─ Alpine Linux chroot: OpenRC, sshd :22, Wi-Fi in headless mode, battery cap, nix-daemon
       └─ systemd-nspawn ── this host (NixOS): systemd, sshd :2200, copyparty 127.0.0.1:3923, FileBrowser Quantum 127.0.0.1:8080, akon-sync 127.0.0.1:8790, cloudflared
```

- **Android stays.** Its kernel, init and vendor services drive the hardware (Wi-Fi firmware, storage encryption, charging). In headless mode its app layer is stopped (SETUP.md §4.9).
- **Alpine is the base layer.** It works on any kernel, keeps SSH on port 22 even if NixOS fails to boot, and has full access to the hardware (Wi-Fi, battery). It starts this container through its `nixos` OpenRC service (SETUP.md §10.4–13.5).
- **NixOS shares the phone's network.** No private network namespace, so services here are reachable at the phone's address.

## Files

| File | Contents |
|---|---|
| `default.nix` | Container basics, SSH, user, Nix settings |
| `storage.nix` | The `storage` system account and the folders under `/srv/storage` |
| `copyparty.nix` | copyparty file server (systemd service written here; nixpkgs has no module) |
| `quantum.nix` | FileBrowser Quantum web file manager (systemd service written here; nixpkgs has the package but no module) |
| `cloudflared.nix` | Cloudflare Tunnel: the public, Access-protected way in |
| `akon-sync.nix` | akon-sync, the self-hosted Akon Money sync server (module from the `akon-money` flake input) |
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
| `myProfiles.zram.enable = false` | Not needed and not possible here. Android already creates a 6 GiB zram swap (`/dev/block/zram0`, `lzo-rle`) at boot, and the container shares the kernel, so NixOS uses it (`free -h` shows it). The container also can't set up its own: `systemd-nspawn` mounts `/sys` read-only (`hot_add: Read-only file system`) and provides no `/dev/zram*` device |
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
| `users.users.storage` (system user) and `users.groups.storage` | One service account for copyparty and FileBrowser Quantum, so both see and write the same files |
| `systemd.tmpfiles.rules`: `d /srv/storage 0700 storage storage`, plus `tmp`, `us`, `users` | Creates the storage folder, the copyparty `/tmp` folder, Quantum's shared `us` folder and its per-person `users` folder, all private to `storage` |

### copyparty.nix

| Setting | Why |
|---|---|
| `/etc/copyparty.conf` → `i: 127.0.0.1`, `p: 3923` | Listen **only on localhost**, port 3923. Nothing on the network reaches copyparty directly; access goes through Cloudflare Tunnel + Access or an SSH tunnel |
| `xff-hdr: cf-connecting-ip`, `xff-src: 127.0.0.1/32`, `rproxy: 1` | Log the real visitor IP from Cloudflare's `cf-connecting-ip` header, trusted only from `cloudflared` on localhost. The header holds exactly one address, hence `rproxy: 1` |
| `e2dsa` | File index: search, dedup and resumable uploads |
| `hist: /var/lib/copyparty/hist` | Keeps the index **out of** `/srv/storage`, so the files folder stays clean |
| `shr: /shr` | Enables share links under `/shr/` |
| `% /var/lib/copyparty/accounts.conf` | Accounts come from a file outside the world-readable Nix store |
| `[/]` → `/srv/storage`, `accs: rwmda: ${redmiUser}` | The whole storage for your account: read, write, move, delete, admin |
| `[/tmp]` → `/srv/storage/tmp`, `accs: rwmd: *` | A scratch folder for **anyone without a copyparty password** (`*`): read, upload, move, delete. Like `/tmp`, it's shared and chaotic by design: guests can delete each other's files. No access to the rest of the storage |
| `flags: vmaxb: 10g` | Caps `/tmp` at 10 GiB **in total** (copyparty's volume size limit), not per person |
| `User`/`Group = "storage"`, `UMask = "0077"` | Shared account, private files |
| `StateDirectory = "copyparty"`, `StateDirectoryMode = "0700"` | systemd creates `/var/lib/copyparty` owned by `storage` |
| `environment.PYTHONUNBUFFERED = "1"` | Log lines reach the journal immediately. Without it Python buffers them, and they showed up minutes late |
| `environment.XDG_CONFIG_HOME = "/var/lib/copyparty"` | copyparty refuses to enable share links without a private writable config location (`untrusted emergency-fallback location`). A system user has no home folder |
| `Restart = "on-failure"` | Restart after crashes |
| `restartTriggers = [ config.environment.etc."copyparty.conf".source ]` | Restarts copyparty when `copyparty.conf` changes. Without it, a deploy that only changes the config file leaves the old config running, because the service unit itself didn't change |

### quantum.nix

FileBrowser Quantum 1.5.2 (`pkgs.filebrowser-quantum`), a modernized FileBrowser fork. Its config is generated from a Nix attribute set with `pkgs.formats.yaml`. Through Cloudflare, it logs people in with the email Cloudflare Access verified; through an SSH tunnel, it shows its password login.

| Setting | Why |
|---|---|
| `server.port = 8080`, `server.listen = "127.0.0.1"` | Localhost only. The `proxy` login trusts a header blindly, so nothing on the network may reach Quantum directly |
| `server.database`, `server.cacheDir` | Under `/var/lib/filebrowser-quantum` and `/var/cache/filebrowser-quantum` (systemd `StateDirectory`/`CacheDirectory`, mode `0700`) |
| Source `Files` (`/srv/storage`) | Everything. For admins only |
| Source `us` (`/srv/storage/us`) | Shared folder for the people you grant |
| Source `Personal` (`/srv/storage/users`), `config.createUserDir = true` | A private folder per granted person: `/srv/storage/users/<username>` |
| `config.defaultEnabled = false` on **all** sources | **Deny by default:** a new account sees no folders until you grant them, so anyone who gets past Cloudflare Access but wasn't meant for Quantum sees nothing |
| `auth.methods.proxy` with `header = "Cf-Access-Authenticated-User-Email"` | The email from Cloudflare Access becomes the username; the account is created on the first visit |
| `auth.methods.password.enabled = true`, `auth.adminUsername = redmiUser` | Password login for `chicken`, the automatic admin and the fallback when Cloudflare is down |
| `userDefaults.account.permissions` (`create`, `modify`, `delete`, `share`, `download`) | What accounts may do in the folders they're granted. Quantum's default is download only. `admin` stays off. (Directly under `userDefaults` is deprecated and logs a warning) |
| `quantum-grant` (`pkgs.writeShellApplication`) | `sudo quantum-grant <email> [--admin]`: creates the person's `Personal` folder and grants `us` + `Personal` (with `--admin` also `Files` and admin), including sidebar links. Uses Quantum's API with the `chicken` password from `admin.env`. The account must exist, i.e. they logged in once |
| `EnvironmentFile = "-/var/lib/filebrowser-quantum/admin.env"` | Supplies `FILEBROWSER_ADMIN_PASSWORD`, so the password never enters the Nix store. Quantum reapplies it on every start. The leading `-` lets the service start before the file exists |
| `restartTriggers = [ configFile ]` | Restart when the generated config changes |
| `User`/`Group = "storage"`, `UMask = "0077"`, `NoNewPrivileges = true` | Same account as copyparty, private files, no privilege escalation |

In 1.5.2 the config layout differs from Quantum's current docs (which describe version 2): `server.database` is a plain path, and `adminUsername`/`adminPassword` sit directly under `auth`. Renaming a source drops it from existing accounts; re-add it in User management (SETUP.md §10.8).

### cloudflared.nix

| Setting | Why |
|---|---|
| `cloudflared tunnel --no-autoupdate --protocol http2 run --token-file /var/lib/cloudflared/token` | Runs the tunnel created in the Cloudflare dashboard. `--protocol http2` (TCP) instead of QUIC, which dropped connections on delayed packets and caused `502`s. The token stays in a file on the phone. Hostnames and their targets are configured in the dashboard, not here, so the domain stays out of git |
| `users.users.cloudflared`, `User`/`Group = "cloudflared"`, `StateDirectory = "cloudflared"` | Its own account, owner of `/var/lib/cloudflared` |
| `unitConfig.ConditionPathExists = "/var/lib/cloudflared/token"` | Skip, don't fail, while there's no token |
| `Restart = "always"`, `RestartSec = 5` | Reconnect after Wi-Fi drops |
| No `LoadCredential` | It fails in this container (`243/CREDENTIALS`); it needs a private mount |

### akon-sync.nix

The sync server of [Akon Money](https://github.com/0x42697262/akon-money), from its own flake (`inputs.akon-money`, imported here only, so no other host gets it). The module defines the service, its user, its folders and its backup timer; this file only sets the options. First-time steps, backups and restore: SETUP.md §10.11.

| Setting | Why |
|---|---|
| `imports = [ inputs.akon-money.nixosModules.akon-sync ]` | The module (`services.akon-sync.*`), with akon-money's own package as the default. `flake.nix` sets `inputs.nixpkgs.follows = "nixpkgs"`, so it builds against this repo's nixpkgs and shares its libraries; the Rust compiler still comes from akon-money's pinned `rust-overlay` |
| `port = 8790` | Localhost only (the module's default `listenAddress = "127.0.0.1"`). Free here: 22, 2200, 3923, 8080 and 20241 (cloudflared's metrics) are taken |
| `registration = "invite"` | Sign-up needs a one-time code from `sudo akon-sync-invite`. The URL is public, so strangers must not be able to create accounts |
| `backupDir = "/var/backup/akon-sync"`, `backupKeep = 14` | A daily backup, the newest 14 kept, in a `0700 akon-sync` folder **outside** `/srv/storage`: there the `storage` account (copyparty, Quantum) could rename or delete them, and `akon-sync` couldn't enter the folder |
| No hostname | The server never needs its public name; it lives only in the Cloudflare dashboard and in the akon-money GitHub variables |

What the module adds: the `akon-sync` system user; `/var/lib/akon-sync` (`0700`, the database and the secret `server-setup`); `akon-sync.service`, hardened, which waits for `server-setup` (`ConditionPathExists`); `akon-sync-backup.timer` (daily); and 2 commands, `akon-sync` and `akon-sync-invite`, which switch to the `akon-sync` user when run with `sudo`. In this container `IPAddressAllow`, `MemoryMax` and `TasksMax` are accepted but not enforced (no BPF firewall and no cgroup controllers here); the localhost bind is what keeps the network out.

### health.nix

`phone-health` prints a battery and storage report, like `smartctl` for this phone. The storage is UFS flash, which `smartctl` doesn't support, so it reads the kernel's `/sys` files instead. Run it as any user; no root needed, since the container can read `/sys`. Only the `newest backup` line needs `sudo` (`ssh redmi-nixos sudo phone-health`), because the backup folder is private to `akon-sync`.

```
$ ssh redmi-nixos sudo phone-health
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

Sync server (akon-sync)
  service          active
  newest backup    5.0 hours ago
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
| `service` | `systemctl is-active akon-sync` | `active`. `inactive` before `akon-sync setup` (SETUP.md §10.11). A `backup job FAILED` line appears when the last backup run failed |
| `newest backup` | Newest `sync-*.db` in `/var/backup/akon-sync` | About 24 hours at most (daily timer). `STALE` after 2 days. `? (run with sudo)` without root |

- `writeShellApplication` runs ShellCheck on the script during the build, and puts `coreutils` and `gawk` on its `PATH`.
- The UFS controller folder is found by pattern (`/sys/devices/platform/soc/*.ufshc`); on this phone it's `4804000.ufshc`.

## Services and ports

| Port | Service | Layer |
|---|---|---|
| 22 | SSH (`ssh redmi-wifi`, or `ssh redmi` over USB with `adb forward tcp:2222 tcp:22`) | Alpine |
| 2200 | SSH (`ssh redmi-nixos`) | this host |
| 3923 (localhost only) | copyparty: `https://cp.<domain>`, or `ssh -N -L 3923:localhost:3923 redmi-nixos`, then `http://localhost:3923` on the PC | this host |
| 8790 (localhost only) | akon-sync: `https://sync.example.com` (your hostname; **no** Access policy, the app can't do an email login), or `ssh -N -L 8790:localhost:8790 redmi-nixos` | this host |
| 8080 (localhost only) | FileBrowser Quantum: `https://files.<domain>`, or `ssh -N -L 8080:localhost:8080 redmi-nixos`, then `http://localhost:8080` | this host |

The public hostnames go through Cloudflare Tunnel, behind Cloudflare Access (email one-time code), with 1 Access application each: Quantum for family only, copyparty for family and guests (SETUP.md §10.9). Their names live in the Cloudflare dashboard, not in this repo. No port on the phone is open to the network except SSH.

## Secrets (on the phone only, not in git)

| File | Contents | Read with |
|---|---|---|
| `/var/lib/copyparty/accounts.conf` | copyparty password (`[accounts]` → `chicken: <password>`) | `ssh redmi-nixos sudo cat /var/lib/copyparty/accounts.conf` |
| `/var/lib/filebrowser-quantum/admin.env` | FileBrowser Quantum admin password (`FILEBROWSER_ADMIN_PASSWORD=…`) | `ssh redmi-nixos sudo cat /var/lib/filebrowser-quantum/admin.env` |
| `/var/lib/filebrowser-quantum/database.db` | Quantum users (including family emails), settings, share links | (binary) |
| `/var/lib/cloudflared/token` | Cloudflare Tunnel token: anyone with it can run your tunnel | `ssh redmi-nixos sudo cat /var/lib/cloudflared/token` |
| `/var/lib/akon-sync/server-setup` | akon-sync's OPAQUE server setup. **Losing it locks every sync account out**; keep 2 offline copies | `ssh redmi-nixos sudo cat /var/lib/akon-sync/server-setup` |
| `/var/lib/akon-sync/sync.db`, `/var/backup/akon-sync/` | akon-sync accounts and their encrypted data (ciphertext only) | (binary) |

How these were created, and how to recreate them: SETUP.md §10.7 (copyparty), §10.8 (FileBrowser Quantum), §10.9 (Cloudflare Tunnel) and §10.11 (akon-sync). The copyparty login form only asks for the password.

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
- **akon-sync updates:** `nix flake update akon-money`, then the same command. A plain `nix flake update` also bumps akon-money to its newest `main` (the input has no pinned rev), so review akon-money's changes before deploying such an update. akon-sync is built on the phone (it isn't in `cache.nixos.org`), so the first deploy and each update compile Rust there. Take a backup first: `ssh redmi-nixos sudo systemctl start akon-sync-backup`.
- **nixpkgs bumps rebuild akon-sync too:** it follows this repo's nixpkgs, so every nixpkgs update recompiles it on the phone (10+ minutes) at the next deploy. redmi's `stdenv.isLinux`/`stdenv.isDarwin is deprecated` warnings come from akon-money's `rust-overlay` pin on this newer nixpkgs; once nixpkgs removes those aliases, redmi stops evaluating until akon-money bumps `rust-overlay` (to fix in akon-money; the stopgap is dropping `follows` in `flake.nix`).
- **First deploy with akon-sync:** until `flake.lock` has an `akon-money` entry, Nix locks it by itself to akon-money's GitHub `main` of the moment. An old `main` has no `nixosModules`, so redmi fails to evaluate, and deploying any other host quietly writes that unreviewed rev into `flake.lock`. Safe order: push akon-money, merge this branch, then `nix flake update akon-money` and commit the lock **before any deploy** (SETUP.md §10.11 Step 1).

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

## Performance

With the headless wakelock in place (SETUP.md §4.9 Step 5): one `gcc -O2` compile of `zstd_compress.c` takes 5.0 s (the i7-13700HX laptop: 1.2 s), 8 in parallel 9.6 s. About 4 times slower per core and about 9 times slower overall than the laptop. Fine for services and small builds; build large packages elsewhere. Without the wakelock the phone suspends constantly and everything is 10 to 100 times slower.

## Limits of this host

| Limit | Cause | Effect |
|---|---|---|
| No PostgreSQL | Needs System V IPC; `CONFIG_SYSVIPC` would break Xiaomi's drivers (SETUP.md §9.5) | No GitLab, Immich. Use SQLite/MariaDB software (e.g. Forgejo) |
| No user namespaces | Container started from a chroot (SETUP.md §9.6) | Nix sandbox off; browser and Flatpak-style sandboxes reduced |
| No pids cgroup / resource limits | Android keeps cgroup controllers on v1 | `TasksMax`, `MemoryMax` etc. aren't enforced |
| No GPU | Android's GPU driver (kgsl) isn't supported by stock Mesa | Software rendering only |
| No per-user storage quotas in FileBrowser Quantum | "File space quotas" is still in progress upstream (its feature table marks it 🚧) | Size limits come from copyparty instead (the 10 GiB `/tmp` folder) |
| No mobile data in headless mode | Android's telephony service is part of the framework that headless mode stops | Mobile data only with headless mode off (`rm /data/alpine/headless`), managed by Android |
| CPU class | Snapdragon 685, roughly a Celeron N5100 / Pentium Silver N5000 | Fine for file serving and light services |
