#!/bin/bash
# Gets what the downloader needs into Python/ (not committed): the embeddable CPython for iOS (BeeWare's
# Python-Apple-support, the build Python's own docs point to) and the pure-Python packages from
# python/requirements.txt. Run once before `xcodegen generate` and again after changing either version.
set -euo pipefail
cd "$(dirname "$0")/.."

PY_TAG=3.14-b15
PY_ASSET=Python-3.14-iOS-support.b15.tar.gz

mkdir -p Python
if [ "$(cat Python/.tag 2>/dev/null)" != "$PY_TAG" ]; then
    rm -rf Python/Python.xcframework
    curl -fsSL -o "Python/$PY_ASSET" "https://github.com/beeware/Python-Apple-support/releases/download/$PY_TAG/$PY_ASSET"
    tar -xzf "Python/$PY_ASSET" -C Python Python.xcframework
    rm "Python/$PY_ASSET"
    echo "$PY_TAG" > Python/.tag
fi

# pure Python only, so one folder serves the device and the simulator
rm -rf Python/app_packages
python3 -m pip install --quiet --disable-pip-version-check --no-deps --only-binary=:all: \
    --target Python/app_packages -r python/requirements.txt
# what pip leaves behind that the app does not need
rm -rf Python/app_packages/bin Python/app_packages/share Python/app_packages/*.dist-info/RECORD
find Python/app_packages -name __pycache__ -type d -prune -exec rm -rf {} +
echo "Python $PY_TAG and $(grep -c '==' python/requirements.txt) packages in Python/"
