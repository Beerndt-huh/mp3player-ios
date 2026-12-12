#!/bin/bash
# Gets the LAME source into vendor/lame/ (not committed): the app converts the downloaded audio to MP3 itself, since
# iOS has no ffmpeg (Mp3Encoder.swift). project.yml builds its encoder library from there with LAME/config.h. Run once
# before `xcodegen generate` and again after changing the version.
# vendor/, not Vendor/: on a Mac's case-insensitive disk both names are the same folder (the submodule's).
set -euo pipefail
cd "$(dirname "$0")/.."

LAME_VERSION=3.100
# the same checksum as Arch Linux's package of 3.100 (PKGBUILD sha256sums)
LAME_SHA256=ddfe36cab873794038ae2c1210557ad34857a4b6bdc515785d1da9e175b1da1e

if [ "$(cat vendor/lame/.version 2>/dev/null)" != "$LAME_VERSION" ]; then
    tmp=$(mktemp -d)
    trap 'rm -rf "$tmp"' EXIT
    curl -fsSL --retry 3 -o "$tmp/lame.tar.gz" \
        "https://downloads.sourceforge.net/project/lame/lame/$LAME_VERSION/lame-$LAME_VERSION.tar.gz"
    if command -v sha256sum > /dev/null; then sum=$(sha256sum "$tmp/lame.tar.gz"); else sum=$(shasum -a 256 "$tmp/lame.tar.gz"); fi
    if [ "${sum%% *}" != "$LAME_SHA256" ]; then
        echo "lame-$LAME_VERSION.tar.gz: wrong checksum ${sum%% *}" >&2
        exit 1
    fi
    rm -rf vendor/lame
    mkdir -p vendor/lame
    tar -xzf "$tmp/lame.tar.gz" -C vendor/lame --strip-components=1
    echo "$LAME_VERSION" > vendor/lame/.version
fi
echo "LAME $LAME_VERSION in vendor/lame/"
