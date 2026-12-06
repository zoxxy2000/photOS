#!/bin/sh

set -e

export TARGET="$1"
export BOARD=$(basename $(dirname ${TARGET}))
export COMMON_DIR=$(dirname $0)
export BOARD_DIR=${COMMON_DIR}/../${BOARD}
export BOOT_DIR=${TARGET}/../images/boot/
export IMG_DIR=${TARGET}/../images

mkdir -p ${BOOT_DIR}

if [ -x ${BOARD_DIR}/postscript.sh ]; then
    ${BOARD_DIR}/postscript.sh
fi

# cleanups
${COMMON_DIR}/cleanups.sh
if [ -x ${BOARD_DIR}/cleanups.sh ]; then
    ${BOARD_DIR}/cleanups.sh
fi

# transform /var contents as needed
rm -rf ${TARGET}/var/cache
rm -rf ${TARGET}/var/lib
rm -rf ${TARGET}/var/lock
rm -rf ${TARGET}/var/log
rm -rf ${TARGET}/var/run
rm -rf ${TARGET}/var/spool
rm -rf ${TARGET}/var/tmp

ln -s /tmp ${TARGET}/var/cache
ln -s /tmp ${TARGET}/var/lock
ln -s /tmp ${TARGET}/var/run
ln -s /tmp ${TARGET}/var/spool
ln -s /tmp ${TARGET}/var/tmp
ln -s /tmp ${TARGET}/run
mkdir -p ${TARGET}/var/lib
mkdir -p ${TARGET}/var/log

# board-specific os.conf
if [ -r ${BOARD_DIR}/os.conf ]; then
    for line in $(cat ${BOARD_DIR}/os.conf); do
        key=$(echo ${line} | cut -d '=' -f 1)
        sed -i -r "s/${key}=.*/${line}/" /${TARGET}/etc/os.conf
    done
fi

# add admin user alias
if ! grep -E '^admin:' ${TARGET}/etc/passwd &> /dev/null; then
    echo "admin:x:0:0:root:/root:/bin/sh" >> ${TARGET}/etc/passwd
fi

# Buildroot packages bring their own init scripts (S10udevd, S01seedrng,
# S50sshd, ...). thingOS has its own set, and rcS stops booting at the first
# script that fails, so only keep the scripts that belong to photOS.
keep_scripts="S79photoframe_upgrade S80photoframe S81webui S81motiondetector"
for f in ${TARGET}/etc/init.d/S*; do
    name=$(basename ${f})
    if [ -e ${COMMON_DIR}/overlay/etc/init.d/${name} ] || \
       [ -e ${BOARD_DIR}/overlay/etc/init.d/${name} ] || \
       echo " ${keep_scripts} " | grep -q " ${name} "; then
        continue
    fi
    echo "removing foreign init script ${name}"
    rm -f ${f}
done

# report daemons that init scripts expect but the image does not contain
for f in ${TARGET}/etc/init.d/S*; do
    for prog in $(grep -oE '^PROG[A-Z_]*="?/[^" ]+' ${f} | sed -E 's/^[^=]+="?//'); do
        if [ ! -e ${TARGET}${prog} ] && [ ! -L ${TARGET}${prog} ]; then
            echo "init check: $(basename ${f}) expects ${prog} (missing, script will skip or fail)"
        fi
    done
done
