#!/system/bin/sh
OUT=/data/local/tmp/bk
mkdir -p $OUT
for p in boot_a boot_b init_boot_a init_boot_b vendor_boot_a vendor_boot_b dtbo_a dtbo_b \
         vbmeta_a vbmeta_b vbmeta_system_a vbmeta_system_b recovery_a recovery_b persist; do
  dd if=/dev/block/bootdevice/by-name/$p of=$OUT/$p.img bs=4M 2>/dev/null && echo "ok $p"
done
cd $OUT && sha256sum *.img > SHA256SUMS
chmod 0644 $OUT/*
