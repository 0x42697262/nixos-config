#!/bin/bash
export PATH=/build/prebuilts-clang/clang-r450784e/bin:$PATH
OBJS="kernel/module.o drivers/base/devres.o drivers/base/platform.o drivers/base/core.o mm/slab_common.o net/core/skbuff.o kernel/cgroup/cgroup.o fs/inode.o kernel/sched/core.o"
for d in /build/bisect/*/; do
  opt=$(basename $d); diffs=0; total=0; names=""
  for o in $OBJS; do
    [ -f "$d/$o" ] || { names="$names (missing $o)"; continue; }
    ref=$(llvm-nm /build/out-stock/$o | awk '$3 ~ /^__crc_/ {print $3, $1}' | sort)
    new=$(llvm-nm $d/$o | awk '$3 ~ /^__crc_/ {print $3, $1}' | sort)
    t=$(echo "$ref" | grep -c .); total=$((total+t))
    dd=$(diff <(echo "$ref") <(echo "$new") | grep -c '^>')
    diffs=$((diffs+dd))
    [ "$dd" -gt 0 ] && names="$names $(basename $o .o)"
  done
  printf "%-28s %4d of %4d CRCs differ %s\n" "$opt" "$diffs" "$total" "$names"
done
