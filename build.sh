#!/bin/bash
#
# Builds photOS with Buildroot. photOS itself is a Buildroot external tree
# (BR2_EXTERNAL): this repository holds only the photOS packages, board files
# and configs. Buildroot is fetched in the pinned version below.

BUILDROOT_VERSION=2026.02.3
BUILDROOT_GIT=https://gitlab.com/buildroot.org/buildroot.git

if [ -z "$1" ]; then
    echo "Usage: $0 <board> [mkimage|mkrelease|make-targets...]"
    echo "    <board>   - raspberrypi (Pi 1, Zero, Zero W)"
    echo "    mkimage   - creates the OS image (.img)"
    echo "    mkrelease - creates the compressed OS image (.img.xz)"
    echo ""
    echo "    for other make targets (menuconfig, linux-menuconfig, ...), see the Buildroot manual"
    exit 1
fi

set -e # exit at first error

board=$1
target=${*:2}
cd "$(dirname "$0")"
basedir=$(pwd)
brdir=$basedir/buildroot-src
outputdir=$basedir/output/$board
boarddir=$basedir/board/$board

if ! [ -f "$basedir/configs/photos_${board}_defconfig" ]; then
    echo "unknown board: $board"
    exit 1
fi

osname=$(source "$basedir/board/common/overlay/etc/version" && echo "$OS_SHORT_NAME")
osversion=$(source "$basedir/board/common/overlay/etc/version" && echo "$OS_VERSION")

# Fetch Buildroot
if [ "$(cat "$brdir/.photos-version" 2> /dev/null)" != "$BUILDROOT_VERSION" ]; then
    echo "fetching Buildroot $BUILDROOT_VERSION"
    rm -rf "$brdir"
    git clone --quiet --depth 1 --branch "$BUILDROOT_VERSION" "$BUILDROOT_GIT" "$brdir"
    echo "$BUILDROOT_VERSION" > "$brdir/.photos-version"
fi

function br_make() {
    make -C "$brdir" O="$outputdir" BR2_EXTERNAL="$basedir" BR2_DL_DIR="$basedir/dl" "$@"
}

mkdir -p "$outputdir"

if ! [ -f "$outputdir/.config" ]; then
    br_make "photos_${board}_defconfig"
fi

if [ "$target" == "mkimage" ]; then
    "$boarddir/mkimage.sh"

elif [ "$target" == "mkrelease" ]; then
    test -f "$outputdir/images/$osname-$board.img" || "$boarddir/mkimage.sh"
    cp "$outputdir/images/$osname-$board.img" "$outputdir/images/$osname-$board-$osversion.img"

    echo "preparing compressed xz image"
    rm -f "$outputdir/images/$osname-$board-$osversion.img.xz"
    xz -6e -T 0 "$outputdir/images/$osname-$board-$osversion.img"
    echo "your xz image is ready at $outputdir/images/$osname-$board-$osversion.img.xz"

elif [ -n "$target" ]; then
    br_make $target

else
    br_make all
    echo "build successful"
fi
