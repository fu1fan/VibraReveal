#!/bin/sh
# Isolated build of the official source. Does not alter Homebrew or system files.
set -eu
TASK_DIR=${VR_LIBUSB_BUILD:-$(mktemp -d /tmp/vibrareveal-libusb13.XXXXXX)}
mkdir -p "$TASK_DIR"
URL=https://github.com/libusb/libusb/releases/download/v1.0.30/libusb-1.0.30.tar.bz2
ARCHIVE="$TASK_DIR/libusb-1.0.30.tar.bz2"
curl --fail --location "$URL" -o "$ARCHIVE"
EXPECTED=fea36f34f9156400209595e300840767ab1a385ede1dc7ee893015aea9c6dbaf
ACTUAL=$(shasum -a 256 "$ARCHIVE" | cut -d ' ' -f 1)
[ "$ACTUAL" = "$EXPECTED" ] || { echo 'libusb archive SHA-256 mismatch' >&2; exit 1; }
tar -xjf "$ARCHIVE" -C "$TASK_DIR"
cd "$TASK_DIR/libusb-1.0.30"
./configure --prefix="$TASK_DIR/install" --disable-shared --enable-static \
    CFLAGS='-O2 -mmacosx-version-min=13.0' LDFLAGS='-mmacosx-version-min=13.0'
make -j4
make install
printf 'PKG_CONFIG_PATH=%s/install/lib/pkgconfig\n' "$TASK_DIR"
