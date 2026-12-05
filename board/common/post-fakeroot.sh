#!/bin/sh
#
# Runs inside fakeroot after Buildroot created users and device nodes.
# thingOS keeps the password file on the data partition: /etc/shadow is a
# link to /data/etc/shadow (S02defaultdata creates it on first boot).
# The link must only be created here, after mkusers, which edits
# /etc/shadow in place and would otherwise follow the link on the build host.

set -e

TARGET="$1"

rm -f "${TARGET}/etc/shadow"
ln -s /data/etc/shadow "${TARGET}/etc/shadow"
