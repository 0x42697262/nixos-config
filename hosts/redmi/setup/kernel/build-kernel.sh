#!/bin/bash
set -euo pipefail
O=$1; PHONE_CONFIG=$2; FRAG=${3:-}
SRC=/build/common
CLANG=/build/prebuilts-clang/clang-r450784e/bin
PAHOLE=/opt/pahole-1.23
SCRIPTS=/build/kbuild-scripts
cd "$SRC"
mkdir -p "$O"
LISTS="android/abi_gki_aarch64 $(sed -n '/^ADDITIONAL_KMI_SYMBOL_LISTS="/,/^"/p' build.config.gki.aarch64 | grep ^android/ | tr '\n' ' ')"
python3 "$SCRIPTS/abi/process_symbols" --out-dir="$O" --out-file=abi_symbollist \
  --report-file=abi_symbollist.report --in-dir="$SRC" $LISTS >/dev/null
"$SCRIPTS/abi/flatten_symbol_list" < "$O/abi_symbollist" > "$O/abi_symbollist.raw"
cp "$PHONE_CONFIG" "$O/.config"
./scripts/config --file "$O/.config" -d UNUSED_SYMBOLS -e TRIM_UNUSED_KSYMS \
  --set-str UNUSED_KSYMS_WHITELIST "$O/abi_symbollist.raw"
if [ -n "$FRAG" ]; then
  grep -E '^CONFIG_[A-Z0-9_]+=y' "$FRAG" | sed 's/^CONFIG_//; s/=y$//' | while read -r opt; do
    ./scripts/config --file "$O/.config" -e "$opt"
  done
fi
printf '%s' '-android13-8-00044-g5682afbff3e0' > .scmversion
export PATH="$CLANG:$PATH" LD_LIBRARY_PATH="$PAHOLE/lib"
M=(make O="$O" ARCH=arm64 LLVM=1 LLVM_IAS=1 KCFLAGS=-D__ANDROID_COMMON_KERNEL__
   BUILD_NUMBER=11501453 PAHOLE="$PAHOLE/bin/pahole")
"${M[@]}" -s olddefconfig
echo "kernelrelease: $("${M[@]}" -s kernelrelease)"
"${M[@]}" -j"$(nproc)" Image modules
ls -l "$O/arch/arm64/boot/Image" "$O/Module.symvers"
