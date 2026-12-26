#!/bin/bash
OPT=$1
cd /build/common
O=/build/bisect/$OPT; rm -rf $O; mkdir -p $O
cp /build/out-stock/.config $O/.config; cp /build/out-stock/abi_symbollist.raw $O/
./scripts/config --file $O/.config --set-str UNUSED_KSYMS_WHITELIST $O/abi_symbollist.raw -e $OPT
[ $OPT = IPC_NS ] && ./scripts/config --file $O/.config -e POSIX_MQUEUE
export PATH=/build/prebuilts-clang/clang-r450784e/bin:$PATH LD_LIBRARY_PATH=/opt/pahole-1.23/lib
M="make O=$O ARCH=arm64 LLVM=1 LLVM_IAS=1 KCFLAGS=-D__ANDROID_COMMON_KERNEL__ BUILD_NUMBER=11501453 PAHOLE=/opt/pahole-1.23/bin/pahole"
$M -s olddefconfig >/dev/null 2>&1
OBJS="kernel/module.o drivers/base/devres.o drivers/base/platform.o drivers/base/core.o mm/slab_common.o net/core/skbuff.o kernel/cgroup/cgroup.o fs/inode.o kernel/sched/core.o"
$M -j6 $OBJS >/dev/null 2>&1 || { echo "$OPT: build failed"; exit; }
diffs=0; total=0
for o in $OBJS; do
  while read -r val sym; do
    total=$((total+1))
    ref=$(llvm-nm /build/out-stock/$o 2>/dev/null | awk -v s="$sym" '$3==s {print $1}')
    [ "$ref" != "$val" ] && diffs=$((diffs+1))
  done < <(llvm-nm $O/$o 2>/dev/null | awk '$3 ~ /^__crc_/ {print $1, $3}')
done
echo "$OPT: $diffs of $total CRCs differ"
