#!/bin/zsh
# Compile « TXT-DIRECT.app » et l'installe dans ~/Applications
set -e
cd "${0:A:h}"
APP="build/TXT-DIRECT.app"
rm -rf build && mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" build/icon.iconset
swiftc -O -swift-version 5 -parse-as-library -target arm64-apple-macos14 -o "$APP/Contents/MacOS/TXTDirect" main.swift teletext.swift htmlexport.swift ui.swift live.swift ndi.swift mdtpanel.swift antiope.swift
cp ../teletext-web/bedstead.otf "$APP/Contents/Resources/"
# Rendu HTML « téléviseur » et décodeur vhs-teletext embarqués : l'app ne dépend plus de ~/vm/vgb100.
# Le décodeur tourne avec un Python 3.13 autonome embarqué (python-build-standalone, ../python-standalone/python) :
# rien à installer sur le Mac. Tk, IDLE, pip, en-têtes et tests sont retirés.
cp -R ../teletext-web "$APP/Contents/Resources/teletext-web"
cp -R ../mdt-panel "$APP/Contents/Resources/mdt-panel" && cp ../teletext-web/bedstead.otf "$APP/Contents/Resources/mdt-panel/"   # onglet MDT
mkdir -p "$APP/Contents/Resources/decoder"
rsync -a --exclude '/include' --exclude '/share' --exclude '/lib/tcl*' --exclude '/lib/tk*' --exclude '/lib/itcl*' \
  --exclude '/lib/thread*' --exclude '/lib/libtcl*' --exclude '/lib/pkgconfig' --exclude '/lib/python3.13/test' \
  --exclude '/lib/python3.13/idlelib' --exclude '/lib/python3.13/tkinter' --exclude '/lib/python3.13/turtledemo' \
  --exclude '/lib/python3.13/ensurepip' --exclude '/lib/python3.13/config-3.13-darwin' --exclude '/lib/python3.13/site-packages/pip*' \
  --exclude '/lib/python3.13/lib-dynload/_tkinter*' --exclude '/bin/pip*' --exclude '/bin/idle*' --exclude '/bin/pydoc*' \
  ../python-standalone/python/ "$APP/Contents/Resources/decoder/python/"
rsync -a --exclude '__pycache__' --exclude 'pip' --exclude 'pip-*' ../tt-venv/lib/python3.13/site-packages/ "$APP/Contents/Resources/decoder/site-packages/"
cat > "$APP/Contents/Resources/decoder/teletext" <<'TT'
#!/bin/sh
D="$(cd "$(dirname "$0")" && pwd)"
PY="$D/python/bin/python3.13"
PYTHONPATH="$D/site-packages" PYTHONDONTWRITEBYTECODE=1 exec "$PY" -s -c 'import sys; from teletext.cli.teletext import teletext; sys.argv[0]="teletext"; teletext()' "$@"
TT
chmod +x "$APP/Contents/Resources/decoder/teletext"
# Décodeur Antiope : pris dans vendor/ (il n'est pas dans tt-venv)
cp ../vendor/teletext/antiope.py ../vendor/teletext/didon_assembly.py ../vendor/teletext/didon_live.py "$APP/Contents/Resources/decoder/site-packages/teletext/"
cat > "$APP/Contents/Resources/decoder/antiope" <<'TT'
#!/bin/sh
D="$(cd "$(dirname "$0")" && pwd)"
PYTHONPATH="$D/site-packages" PYTHONDONTWRITEBYTECODE=1 VECLIB_MAXIMUM_THREADS=1 exec "$D/python/bin/python3.13" -s -m teletext.antiope "$@"
TT
chmod +x "$APP/Contents/Resources/decoder/antiope"
# Bibliothèque NDI (runtime NDI 6, partie arm64 seulement) chargée par ndi.swift
NDILIB="/Library/NDI SDK for Apple/lib/macOS/libndi.dylib"
if [ -f "$NDILIB" ]; then
  mkdir -p "$APP/Contents/Frameworks"
  lipo "$NDILIB" -thin arm64 -output "$APP/Contents/Frameworks/libndi.dylib" 2>/dev/null || cp "$NDILIB" "$APP/Contents/Frameworks/"
  cp "/Library/NDI SDK for Apple/licenses/libndi_licenses.txt" "$APP/Contents/Resources/" 2>/dev/null || true
fi
# Module de capture natif (libusb liée statiquement) + séquences d'initialisation du boîtier
LIBUSB=$(/opt/homebrew/bin/brew --prefix libusb)
clang -O2 -Wall -I$LIBUSB/include/libusb-1.0 -o "$APP/Contents/MacOS/vgbcapture" ../native/vgbcapture.c $LIBUSB/lib/libusb-1.0.a -framework IOKit -framework CoreFoundation -framework Security
mkdir -p "$APP/Contents/Resources/vgb"
cp ../native/probe.seq ../native/input0.seq ../native/input1.seq ../native/start.seq ../native/video.seq ../native/startv.seq ../native/startav.seq "$APP/Contents/Resources/vgb/"
# Séquences propres aux autres boîtiers (sinon celles du VGB100 sont reprises) : Hauppauge USB-Live 2
python3 ../native/make_usblive2.py >/dev/null
mkdir -p "$APP/Contents/Resources/vgb/usblive2" && cp ../native/usblive2/*.seq "$APP/Contents/Resources/vgb/usblive2/"
swiftc -O -o build/mkicon icon.swift && build/mkicon build/icon-1024.png
for s in 16 32 128 256 512; do
  sips -z $s $s build/icon-1024.png --out build/icon.iconset/icon_${s}x${s}.png >/dev/null
  sips -z $((s*2)) $((s*2)) build/icon-1024.png --out build/icon.iconset/icon_${s}x${s}@2x.png >/dev/null
done
iconutil -c icns build/icon.iconset -o "$APP/Contents/Resources/AppIcon.icns"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>TXT-DIRECT</string>
  <key>CFBundleDisplayName</key><string>TXT-DIRECT</string>
  <key>CFBundleIdentifier</key><string>local.vgb100.capture-teletexte</string>
  <key>CFBundleExecutable</key><string>TXTDirect</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>2.2.1</string>
  <key>CFBundleVersion</key><string>2</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>CFBundleDevelopmentRegion</key><string>fr</string>
</dict></plist>
PLIST
codesign --force --sign - "$APP" 2>&1 | grep -v "replacing existing signature" || true
[[ "$1" == --no-install ]] && { echo "Construit : app/$APP (pas installé)"; exit 0; }
mkdir -p ~/Applications
rm -rf ~/Applications/"Capture Télétexte.app" ~/Applications/"TXT-DIRECT.app"
cp -R "$APP" ~/Applications/
echo "Installé : ~/Applications/TXT-DIRECT.app"
