#!/bin/bash
# Xcode build phase (project.yml, "Install Python"): puts the Python standard library, the downloader's packages
# and its own code into the app, after the resources are copied and before the app is signed.
#
#   <app>/python/lib/python3.14/            the standard library (PYTHONHOME is <app>/python)
#   <app>/python/lib/python3.14/site-packages/   yt-dlp and friends (Python/app_packages)
#   <app>/app/                              mp3dl.py (python/app)
#   <app>/Frameworks/<module>.framework     every binary module (.so): iOS only loads code from frameworks
#
# Adapted from Python.xcframework/build/utils.sh (BeeWare): the same steps, but the binary modules are signed only
# when this build signs at all (CI builds the simulator app and the .ipa for SideStore unsigned; SideStore signs
# everything on the phone), and only one architecture is installed (the project builds arm64 only).
set -euo pipefail

XCF="$PROJECT_DIR/Python/Python.xcframework"
if [ ! -d "$XCF" ]; then
    echo "error: Python/Python.xcframework is missing: run scripts/fetch-python.sh first"
    exit 1
fi

case "$EFFECTIVE_PLATFORM_NAME" in
    -iphonesimulator) SLICE=ios-arm64_x86_64-simulator ;;
    -iphoneos) SLICE=ios-arm64 ;;
    *) echo "error: unsupported platform $EFFECTIVE_PLATFORM_NAME"; exit 1 ;;
esac
ARCH=arm64
APP="$CODESIGNING_FOLDER_PATH"

# the standard library: the shared part, then this architecture's binary modules
mkdir -p "$APP/python/lib"
rsync -a --delete "$XCF/lib/" "$APP/python/lib/" --exclude 'libpython*.dylib'
rsync -a "$XCF/$SLICE/lib-$ARCH/" "$APP/python/lib/" --exclude 'libpython*.dylib'
PYLIB=$(ls -1 "$APP/python/lib" | grep -E '^python3\.[0-9]+$')

# the packages and the app's own Python code
rm -rf "$APP/python/lib/$PYLIB/site-packages"
rsync -a "$PROJECT_DIR/Python/app_packages/" "$APP/python/lib/$PYLIB/site-packages/"
mkdir -p "$APP/app"
rsync -a --delete "$PROJECT_DIR/python/app/" "$APP/app/" --exclude __pycache__

sign() {
    if [ "${CODE_SIGNING_ALLOWED:-YES}" = "YES" ] && [ -n "${EXPANDED_CODE_SIGN_IDENTITY:-}" ]; then
        /usr/bin/codesign --force --sign "$EXPANDED_CODE_SIGN_IDENTITY" ${OTHER_CODE_SIGN_FLAGS:-} -o runtime \
            --timestamp=none --preserve-metadata=identifier,entitlements,flags --generate-entitlement-der "$1"
    fi
}

# every .so becomes Frameworks/<dotted.module.name>.framework; a .fwork file left in its place tells Python where
# it went (CPython's iOS loader reads it)
TEMPLATE="$XCF/build/iOS-dylib-Info-template.plist"
find "$APP/python" -name "*.so" | while read -r SO; do
    REL=${SO#"$APP"/}
    MODULE_REL=${REL#python/lib/$PYLIB/lib-dynload/}
    MODULE_REL=${MODULE_REL#python/lib/$PYLIB/site-packages/}
    NAME=$(echo "$MODULE_REL" | cut -d "." -f 1 | tr "/" ".")
    FW="Frameworks/$NAME.framework"
    mkdir -p "$APP/$FW"
    cp "$TEMPLATE" "$APP/$FW/Info.plist"
    plutil -replace CFBundleExecutable -string "$NAME" "$APP/$FW/Info.plist"
    plutil -replace CFBundleIdentifier -string "$(echo "$PRODUCT_BUNDLE_IDENTIFIER.$NAME" | tr "_" "-")" "$APP/$FW/Info.plist"
    mv "$SO" "$APP/$FW/$NAME"
    echo "$FW/$NAME" > "${SO%.so}.fwork"
    echo "${REL%.so}.fwork" > "$APP/$FW/$NAME.origin"
    XCPRIVACY="$(dirname "$SO")/$(basename "$SO" | cut -d "." -f 1).xcprivacy"
    if [ -e "$XCPRIVACY" ]; then mv "$XCPRIVACY" "$APP/$FW/PrivacyInfo.xcprivacy"; fi
    sign "$APP/$FW"
done
echo "Python $PYLIB installed into the app"
