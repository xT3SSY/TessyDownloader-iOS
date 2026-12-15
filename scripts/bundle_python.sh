#!/bin/bash
# Mette dentro l'app compilata: libreria standard Python, pacchetti (yt-dlp, gallery-dl…)
# e il codice del motore. Converte i moduli binari .so in .framework come richiede iOS.
#
# Uso: scripts/bundle_python.sh <App.app> <Python.xcframework> <site-packages> <cartella codice python>
# (Stessa logica di Python.xcframework/build/utils.sh, ma senza firma: la fa AltStore.)
set -euo pipefail

abspath() { (cd "$1" && pwd); }
APP="$(abspath "$1")"
XCF="$(abspath "$2")"
SITE="$(abspath "$3")"
PYAPP="$(abspath "$4")"
BUNDLE_ID="${BUNDLE_ID:-com.mattia.tessydownloader.ios}"
SLICE="$XCF/ios-arm64"

echo "== Libreria standard"
mkdir -p "$APP/python/lib"
if [ -d "$XCF/lib" ]; then
  rsync -a "$XCF/lib/" "$APP/python/lib/" --exclude 'libpython*.dylib'
  if [ -d "$SLICE/lib-arm64" ]; then
    rsync -a "$SLICE/lib-arm64/" "$APP/python/lib/" --exclude 'libpython*.dylib'
  fi
else
  rsync -a "$SLICE/lib/" "$APP/python/lib/" --exclude 'libpython*.dylib'
fi

PYLIB=$(cd "$APP/python/lib" && ls -d python3.* | grep -E '^python3\.[0-9]+$' | head -1)
if [ -z "$PYLIB" ]; then echo "Cartella python3.x non trovata"; ls -la "$APP/python/lib"; exit 1; fi
STDLIB="$APP/python/lib/$PYLIB"
echo "Trovata $PYLIB"

# alleggerisco: parti della libreria standard che non servono in un'app
for d in test idlelib tkinter turtledemo ensurepip lib2to3 pydoc_data venv; do
  rm -rf "$STDLIB/$d"
done
find "$STDLIB" -name "__pycache__" -type d -prune -exec rm -rf {} +

echo "== Pacchetti Python"
rm -rf "$STDLIB/site-packages"
mkdir -p "$STDLIB/site-packages"
rsync -a "$SITE/" "$STDLIB/site-packages/"
find "$STDLIB/site-packages" -name "__pycache__" -type d -prune -exec rm -rf {} +

echo "== Codice del motore"
rm -rf "$APP/app"
mkdir -p "$APP/app"
rsync -a "$PYAPP/" "$APP/app/"

echo "== Python.framework"
mkdir -p "$APP/Frameworks"
if [ ! -d "$APP/Frameworks/Python.framework" ]; then
  echo "Python.framework non incorporato da Xcode: lo copio io"
  rsync -a "$SLICE/Python.framework" "$APP/Frameworks/"
fi
rm -rf "$APP/Frameworks/Python.framework/Headers"

echo "== Moduli binari -> framework"
TEMPLATE=$(ls "$XCF"/build/*dylib-Info-template.plist 2>/dev/null | head -1 || true)
cd "$APP"
COUNT=0
while IFS= read -r REL; do
  REL="${REL#./}"
  case "$REL" in
    "python/lib/$PYLIB/lib-dynload/"*) BASE="python/lib/$PYLIB/lib-dynload/" ;;
    "python/lib/$PYLIB/site-packages/"*) BASE="python/lib/$PYLIB/site-packages/" ;;
    *) BASE="" ;;
  esac
  PYEXT="${REL#"$BASE"}"
  MOD=$(echo "$PYEXT" | cut -d "." -f 1 | tr "/" ".")
  FW="Frameworks/$MOD.framework"
  mkdir -p "$FW"
  if [ -n "$TEMPLATE" ]; then
    cp "$TEMPLATE" "$FW/Info.plist"
    plutil -replace CFBundleExecutable -string "$MOD" "$FW/Info.plist"
    plutil -replace CFBundleIdentifier -string "$(echo "$BUNDLE_ID.$MOD" | tr "_" "-")" "$FW/Info.plist"
  else
    cat > "$FW/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleExecutable</key><string>$MOD</string>
  <key>CFBundleIdentifier</key><string>$(echo "$BUNDLE_ID.$MOD" | tr "_" "-")</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundlePackageType</key><string>FMWK</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleSupportedPlatforms</key><array><string>iPhoneOS</string></array>
  <key>CFBundleVersion</key><string>1</string>
  <key>MinimumOSVersion</key><string>13.0</string>
</dict></plist>
PLIST
  fi
  mv "$REL" "$FW/$MOD"
  echo "$FW/$MOD" > "${REL%.so}.fwork"
  echo "${REL%.so}.fwork" > "$FW/$MOD.origin"
  XCP="$(dirname "$REL")/$(basename "$REL" | cut -d "." -f 1).xcprivacy"
  if [ -e "$XCP" ]; then mv "$XCP" "$FW/PrivacyInfo.xcprivacy"; fi
  COUNT=$((COUNT + 1))
done < <(find "python/lib/$PYLIB/lib-dynload" "python/lib/$PYLIB/site-packages" -name "*.so")
echo "Convertiti $COUNT moduli binari"

echo "== Fatto. Dimensione app:"
du -sh .
