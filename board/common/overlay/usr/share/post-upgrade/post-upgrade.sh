#!/bin/bash
# Runs once after every firmware update (from S14postupgrade).
#
# /usr is an overlay with its upper layer on /data/usr. A file that was
# edited by hand on the frame stays in /data/usr and would hide the new
# version of that file from the update forever. Remove such copies of
# the files photOS itself ships, so the updated versions are used.

for f in /usr/bin/photoframe.sh /usr/bin/motion_detector.py /usr/bin/thingos_webui
do
    if [ -e "/data${f}" ]; then
        echo "removing locally modified copy /data${f}"
        rm -f "/data${f}"
    fi
done

if [ -d /data/usr/share/photoframe ]; then
    echo "removing locally modified copy /data/usr/share/photoframe"
    rm -rf /data/usr/share/photoframe
fi
