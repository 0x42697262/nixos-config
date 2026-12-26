#!/bin/bash
SYMVERS=$1; MODDIR=$2
declare -A have
while read -r crc sym mod rest; do have[$sym]=$crc; [ "$mod" = vmlinux ] && vm[$sym]=1; done < "$SYMVERS"
declare -A vmsym
while read -r crc sym mod rest; do [ "$mod" = vmlinux ] && vmsym[$sym]=$crc; done < "$SYMVERS"
declare -A modexp
for f in $(find "$MODDIR" -name '*.ko'); do
  for s in $(nm "$f" 2>/dev/null | awk '$3 ~ /^__ksymtab_/ {sub("__ksymtab_","",$3); print $3}'); do modexp[$s]=1; done
done
ok=0; bad=0; missing=0; badmods=()
for f in $(find "$MODDIR" -name '*.ko'); do
  modbad=0
  while read -r crc sym; do
    [ -n "${modexp[$sym]}" ] && [ -z "${vmsym[$sym]}" ] && continue
    if [ -z "${vmsym[$sym]}" ]; then missing=$((missing+1)); modbad=1; echo "MISSING $sym ($(basename $f))" >> /tmp/crc-report.txt
    elif [ "${vmsym[$sym]}" != "$crc" ]; then bad=$((bad+1)); modbad=1; echo "CRC-MISMATCH $sym ($(basename $f)) want $crc have ${vmsym[$sym]}" >> /tmp/crc-report.txt
    else ok=$((ok+1)); fi
  done < <(modprobe --dump-modversions "$f" 2>/dev/null)
  [ $modbad = 1 ] && badmods+=("$(basename $f)")
done
echo "symbol checks: $ok OK, $bad CRC mismatches, $missing missing exports; modules affected: ${#badmods[@]}"
