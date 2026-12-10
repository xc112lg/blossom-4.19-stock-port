# AnyKernel3 installer for the Blossom 4.19 kernel.
properties() { '
kernel.string=Blossom Sashimi 4.19 (Neutron Clang)
do.devicecheck=1
do.modules=0
do.systemless=0
do.cleanup=1
do.cleanuponabort=1
device.name1=dandelion
device.name2=angelica
device.name3=angelican
device.name4=cattail
device.name5=angelicain
device.name6=blossom
device.name7=dandelion_in
device.name8=dandelion_id
device.name9=dandelion_p
device.name10=angelica_in
device.name11=angelica_id
device.name12=angelica_p
device.name13=angelicain_in
device.name14=cattail_in
device.name15=cattail_id
device.name16=cattail_p
device.name17=angelican_in
device.name18=angelican_id
device.name19=angelican_p
device.name20=dandelion_c3l2
device.name21=c3l2
'; }

BLOCK=boot
IS_SLOT_DEVICE=0
RAMDISK_COMPRESSION=auto
PATCH_VBMETA_FLAG=0
NO_VBMETA_PARTITION_PATCH=1
. tools/ak3-core.sh

split_boot
if ! grep -aq 'Linux version 4\.19\.[0-9]' "$SPLITIMG/kernel"; then
    abort "Blossom Sashimi requires an installed 4.19 boot image."
fi
flash_boot
