#!/bin/sh

set -e

RPI_FW_DIR=${TARGET}/../images/rpi-firmware

cp ${BOARD_DIR}/config.txt ${BOOT_DIR}
cp ${BOARD_DIR}/cmdline.txt ${BOOT_DIR}
cp ${BOARD_DIR}/fwupdater.gz ${BOOT_DIR}
cp ${BOARD_DIR}/initrd.gz ${BOOT_DIR}
cp ${IMG_DIR}/zImage ${BOOT_DIR}/kernel.img
for dtb in ${IMG_DIR}/bcm2708-rpi-*.dtb; do
    cp ${dtb} ${BOOT_DIR}
done
cp ${RPI_FW_DIR}/bootcode.bin ${BOOT_DIR}
cp ${RPI_FW_DIR}/start.elf ${BOOT_DIR}
cp ${RPI_FW_DIR}/fixup.dat ${BOOT_DIR}

# copy overlays
mkdir -p ${BOOT_DIR}/overlays
cp ${RPI_FW_DIR}/overlays/*.dtbo ${BOOT_DIR}/overlays
cp ${RPI_FW_DIR}/overlays/overlay_map.dtb ${BOOT_DIR}/overlays

# The boot partition is only 30 MB and must keep its size, so that updates
# keep working in place. Fail early if it would not fit.
size_kb=$(du -sk ${BOOT_DIR} | cut -f 1)
echo "boot partition contents: ${size_kb} kB"
if [ ${size_kb} -gt 29000 ]; then
    echo "boot partition contents do not fit into 30 MB"
    exit 1
fi

# modules are xz-compressed; if depmod could not read them, udev cannot
# autoload drivers (no WiFi). Fail the build instead of shipping that.
for m in brcmfmac cfg80211; do
    if ! grep -q "/${m}.ko" ${TARGET}/lib/modules/*/modules.dep; then
        echo "ERROR: ${m} missing from modules.dep (depmod problem)"
        exit 1
    fi
done
