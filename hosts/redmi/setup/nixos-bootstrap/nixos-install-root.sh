#!/bin/sh
set -e
TOP=$(readlink -f "$1"); ROOT=${2:-/var/lib/machines/redmi}
mkdir -p "$ROOT"
nix copy --no-check-sigs --to "local?root=$ROOT" "$TOP"
nix-env --store "local?root=$ROOT" -p "$ROOT/nix/var/nix/profiles/system" --set "$TOP"
mkdir -p "$ROOT/etc" "$ROOT/sbin" "$ROOT/usr" "$ROOT/var" "$ROOT/root" "$ROOT/tmp"
chmod 1777 "$ROOT/tmp"
ln -sfn /nix/var/nix/profiles/system/init "$ROOT/sbin/init"
cp -L "$TOP/etc/os-release" "$ROOT/etc/os-release" 2>/dev/null || true
touch "$ROOT/etc/NIXOS"
echo "installed $TOP into $ROOT"
du -sh "$ROOT/nix/store" 2>/dev/null
