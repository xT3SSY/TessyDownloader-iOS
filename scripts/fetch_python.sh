#!/bin/bash
# Scarica Python per iOS (BeeWare Python-Apple-support) in Support/Python.xcframework
set -euo pipefail

PY_TAG="${PY_TAG:-3.14-b15}"
PY_VER="${PY_TAG%%-*}"
PY_BUILD="${PY_TAG##*-}"
URL="https://github.com/beeware/Python-Apple-support/releases/download/${PY_TAG}/Python-${PY_VER}-iOS-support.${PY_BUILD}.tar.gz"

rm -rf Support
mkdir -p Support/_tmp
echo "Scarico $URL"
curl -fL --retry 3 -o Support/_tmp/python.tar.gz "$URL"
tar -xzf Support/_tmp/python.tar.gz -C Support/_tmp

XCF=$(find Support/_tmp -maxdepth 3 -type d -name "Python.xcframework" | head -1)
if [ -z "$XCF" ]; then
  echo "Python.xcframework non trovato nel pacchetto:"; find Support/_tmp -maxdepth 3; exit 1
fi
mv "$XCF" Support/Python.xcframework
rm -rf Support/_tmp

echo "Contenuto di Python.xcframework:"
ls -la Support/Python.xcframework
ls -la Support/Python.xcframework/ios-arm64 || true
ls Support/Python.xcframework/build || true
